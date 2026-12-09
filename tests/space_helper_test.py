#!/usr/bin/env python3
"""Unit and security-guardrail tests for helpers/space_helper.py."""

from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
HELPER = REPO_ROOT / "helpers" / "space_helper.py"


def run_helper(args: list[str], env_extra: dict[str, str] | None = None) -> tuple[int, dict]:
    env = dict(os.environ)
    if env_extra:
        env.update(env_extra)
    proc = subprocess.run(
        [sys.executable, str(HELPER), *args],
        capture_output=True,
        text=True,
        env=env,
        timeout=15,
        check=False,
    )
    return proc.returncode, json.loads(proc.stdout)


class SpaceHelperTest(unittest.TestCase):
    def test_summary_and_drives(self) -> None:
        code, data = run_helper(["summary"])
        self.assertEqual(code, 0)
        self.assertTrue(data["ok"])
        self.assertGreater(data["totalBytes"], 0)
        self.assertIsInstance(data["drives"], list)

        code2, drives = run_helper(["drives"])
        self.assertEqual(code2, 0)
        self.assertTrue(drives["ok"])

    def test_scan_temp_tree_ignores_symlinks_and_dedups_hardlinks(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            runtime = root / "rt"
            runtime.mkdir()
            scan_dir = root / "tree"
            (scan_dir / "code").mkdir(parents=True)
            (scan_dir / "media").mkdir(parents=True)

            big = scan_dir / "code" / "bundle.bin"
            big.write_bytes(b"a" * 200_000)
            # Hardlink should NOT double-count
            os.link(big, scan_dir / "code" / "bundle_link.bin")
            # Symlink to outside /usr must NOT be followed
            os.symlink("/usr", scan_dir / "code" / "usr_link")

            vid = scan_dir / "media" / "clip.mp4"
            vid.write_bytes(b"b" * 80_000)

            code, res = run_helper(["scan", str(scan_dir), "--force"], {"XDG_RUNTIME_DIR": str(runtime)})
            self.assertEqual(code, 0)
            self.assertTrue(res["ok"])
            self.assertFalse(res["cached"])
            names = [it["name"] for it in res["items"]]
            self.assertEqual(names, ["code", "media"])
            # Hardlink deduplicated: code dir should be ~200 KB (not ~400 KB)
            self.assertLess(res["items"][0]["bytes"], 300_000)
            self.assertGreaterEqual(res["items"][0]["bytes"], 190_000)

            # Second call hits owner-only runtime cache
            code2, res2 = run_helper(["scan", str(scan_dir)], {"XDG_RUNTIME_DIR": str(runtime)})
            self.assertEqual(code2, 0)
            self.assertTrue(res2["cached"])

    def test_reclaim_and_trash_guardrails_in_isolated_home(self) -> None:
        with tempfile.TemporaryDirectory() as fake_home:
            home = Path(fake_home)
            env = {
                "HOME": str(home),
                "XDG_DATA_HOME": str(home / ".local" / "share"),
                "XDG_CACHE_HOME": str(home / ".cache"),
                "XDG_RUNTIME_DIR": str(home / ".runtime"),
            }
            (home / ".runtime").mkdir(mode=0o700)
            (home / ".ssh").mkdir()
            (home / ".ssh" / "id_ed25519").write_text("secret")
            (home / ".cache" / "demo-cache").mkdir(parents=True)
            (home / ".cache" / "demo-cache" / "blob.bin").write_bytes(b"x" * 2_000_000)

            proj = home / "Work" / "web"
            (proj / "node_modules").mkdir(parents=True)
            (proj / "node_modules" / "pkg.bin").write_bytes(b"y" * 6_000_000)

            dl = home / "Downloads"
            dl.mkdir()
            big_iso = dl / "distro.iso"
            big_iso.write_bytes(b"z" * 12_000_000)

            code, rec = run_helper(["reclaim", "10"], env)
            self.assertEqual(code, 0)
            self.assertTrue(rec["ok"])
            groups = {g["id"]: g for g in rec["groups"]}
            self.assertEqual(groups["artifacts"]["itemCount"], 1)
            self.assertEqual(groups["caches"]["itemCount"], 1)
            self.assertEqual(groups["large"]["itemCount"], 1)

            # Protected paths must ALWAYS be rejected
            for bad in ["/", "/etc/passwd", str(home), str(home / ".ssh"), str(home / ".ssh" / "id_ed25519"), str(dl), f"{home}/Downloads/../.ssh"]:
                _, out = run_helper(["trash-move", bad], env)
                self.assertFalse(out["ok"], f"must reject protected path {bad}")

            # Non-protected file moves cleanly to Trash and can be restored
            _, mv = run_helper(["trash-move", str(big_iso)], env)
            self.assertTrue(mv["ok"], mv)
            self.assertFalse(big_iso.exists())
            trash_name = mv["trashName"]
            self.assertTrue(trash_name)

            # Traversal restore attempt must fail
            _, bad_restore = run_helper(["trash-restore", "../escape"], env)
            self.assertFalse(bad_restore["ok"])

            # Real restore brings the file back
            _, rst = run_helper(["trash-restore", trash_name], env)
            self.assertTrue(rst["ok"], rst)
            self.assertTrue(big_iso.exists())

    def test_drive_actions_reject_invalid_and_system_devices(self) -> None:
        for bad in ["; rm -rf /", "/etc/passwd", "/dev/../etc/shadow", "/dev/mapper/root"]:
            _, out = run_helper(["drive-eject", bad])
            self.assertFalse(out["ok"], f"must reject {bad}")
            _, out2 = run_helper(["drive-mount", bad])
            self.assertFalse(out2["ok"], f"must reject {bad}")


if __name__ == "__main__":
    unittest.main()
