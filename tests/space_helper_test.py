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

    def test_trash_empty_requires_gio_rejects_symlinks_and_surfaces_partial_cleanup(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            home = root / "home"
            xdg_data = home / ".local" / "share"
            trash = xdg_data / "Trash"
            files_dir = trash / "files"
            info_dir = trash / "info"
            victim = root / "victim"
            victim.mkdir(parents=True)
            precious = victim / "keep.txt"
            precious.write_text("do not delete")

            empty_bin = root / "empty-bin"
            empty_bin.mkdir()
            base_env = {
                "HOME": str(home),
                "XDG_DATA_HOME": str(xdg_data),
                "XDG_CACHE_HOME": str(home / ".cache"),
                "XDG_RUNTIME_DIR": str(root / "run"),
            }
            (root / "run").mkdir()

            # 1. Missing gio must refuse instead of running a manual rmtree fallback
            files_dir.mkdir(parents=True)
            info_dir.mkdir(parents=True)
            trashed = files_dir / "sample.bin"
            trashed.write_bytes(b"a" * 4096)
            no_gio_env = {**base_env, "PATH": str(empty_bin)}
            _, res = run_helper(["trash-empty"], no_gio_env)
            self.assertFalse(res["ok"])
            self.assertEqual(res["action"], "trash-empty")
            self.assertIn("gio", res["error"].lower())
            self.assertTrue(trashed.exists(), "file must remain untouched without gio")

            # Helper stub bin directory for gio behavior checks
            stub_bin = root / "stub-bin"
            stub_bin.mkdir()
            gio_stub = stub_bin / "gio"
            stub_env = {**base_env, "PATH": str(stub_bin)}

            # 2. Stub gio exiting 0 while deleting everything succeeds
            gio_stub.write_text(
                f"#!{sys.executable}\n"
                "import os\n"
                'root_tr = os.path.join(os.environ["XDG_DATA_HOME"], "Trash")\n'
                'for sub in ("files", "info"):\n'
                "    d = os.path.join(root_tr, sub)\n"
                "    if os.path.isdir(d):\n"
                "        for name in os.listdir(d):\n"
                "            os.unlink(os.path.join(d, name))\n"
            )
            gio_stub.chmod(0o755)
            _, ok_res = run_helper(["trash-empty"], stub_env)
            self.assertTrue(ok_res["ok"], ok_res)
            self.assertFalse(trashed.exists())

            # 3. Partial cleanup (gio exits 0 but leaves an item) must report failure
            leftover = files_dir / "stuck.bin"
            leftover.write_bytes(b"b" * 2048)
            gio_stub.write_text(f"#!{sys.executable}\nimport sys; sys.exit(0)\n")
            gio_stub.chmod(0o755)
            _, partial_res = run_helper(["trash-empty"], stub_env)
            self.assertFalse(partial_res["ok"])
            self.assertEqual(partial_res["action"], "trash-empty")
            self.assertIn("1 item", partial_res["error"])

            # 4. Non-zero gio exit must report failure with stderr
            gio_stub.write_text(
                f"#!{sys.executable}\n"
                "import sys\n"
                'sys.stderr.write("permission denied\\n")\n'
                "sys.exit(1)\n"
            )
            gio_stub.chmod(0o755)
            _, fail_res = run_helper(["trash-empty"], stub_env)
            self.assertFalse(fail_res["ok"])
            self.assertIn("permission denied", fail_res["error"])

            # 5. Redirected Trash/files symlink must be refused before invoking gio
            gio_stub.write_text(
                f"#!{sys.executable}\n"
                "import os\n"
                'open(os.path.join(os.environ["HOME"], "gio_ran"), "w").write("1")\n'
            )
            gio_stub.chmod(0o755)
            leftover.unlink()
            files_dir.rmdir()
            files_dir.symlink_to(victim)
            _, sym_res = run_helper(["trash-empty"], stub_env)
            self.assertFalse(sym_res["ok"])
            self.assertIn("symlink", sym_res["error"].lower())
            self.assertTrue(precious.exists(), "victim file outside Trash must be untouched")
            self.assertFalse((home / "gio_ran").exists(), "gio must not run on symlinked Trash")

            # Also verify trash-move refuses redirected Trash/files symlink
            dl = home / "Downloads"
            dl.mkdir(parents=True, exist_ok=True)
            cand = dl / "note.txt"
            cand.write_text("hi")
            _, mv_sym = run_helper(["trash-move", str(cand)], stub_env)
            self.assertFalse(mv_sym["ok"])
            self.assertIn("symlink", mv_sym["error"].lower())

            # 6. Redirected Trash/info symlink must also be refused
            files_dir.unlink()
            files_dir.mkdir()
            info_dir.rmdir()
            info_dir.symlink_to(victim)
            _, info_sym = run_helper(["trash-empty"], stub_env)
            self.assertFalse(info_sym["ok"])
            self.assertIn("symlink", info_sym["error"].lower())
            self.assertTrue(precious.exists())

    def test_trash_move_fallback_preserves_existing_trashinfo_and_restore_blocks_symlink_escape(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            home = root / "home"
            xdg_data = home / ".local" / "share"
            trash = xdg_data / "Trash"
            files_dir = trash / "files"
            info_dir = trash / "info"
            dl = home / "Downloads"
            outside = root / "outside"
            empty_bin = root / "empty-bin"
            for d in (files_dir, info_dir, dl, outside, empty_bin, root / "run"):
                d.mkdir(parents=True)

            env = {
                "HOME": str(home),
                "XDG_DATA_HOME": str(xdg_data),
                "XDG_CACHE_HOME": str(home / ".cache"),
                "XDG_RUNTIME_DIR": str(root / "run"),
                "PATH": str(empty_bin),
            }

            # Pre-existing .trashinfo belonging to another move must never be removed or overwritten
            existing_info = info_dir / "report.txt.trashinfo"
            original_meta = "[Trash Info]\nPath=/other/report.txt\nDeletionDate=2026-01-01T00:00:00\n"
            existing_info.write_text(original_meta)

            cand = dl / "report.txt"
            cand.write_text("new file")
            _, mv = run_helper(["trash-move", str(cand)], env)
            self.assertTrue(mv["ok"], mv)
            self.assertEqual(existing_info.read_text(), original_meta, "existing .trashinfo preserved untouched")
            self.assertEqual(mv["trashName"], "report.txt.2")
            self.assertTrue((info_dir / "report.txt.2.trashinfo").exists())

            # Restore through a parent symlink pointing outside HOME must be refused without creating dirs outside
            link_out = home / "escape-link"
            link_out.symlink_to(outside)
            (files_dir / "evil.txt").write_text("payload")
            (info_dir / "evil.txt.trashinfo").write_text(
                f"[Trash Info]\nPath={link_out}/nested/evil.txt\nDeletionDate=2026-01-01T00:00:00\n"
            )
            _, bad_rst = run_helper(["trash-restore", "evil.txt"], env)
            self.assertFalse(bad_rst["ok"])
            self.assertFalse((outside / "nested").exists(), "must not create dirs outside HOME")
            self.assertTrue((files_dir / "evil.txt").exists())

            # Exhausting unique .trashinfo slots must fail WITHOUT deleting any pre-existing .trashinfo
            for i in range(1, 130):
                nm = "busy.txt" if i == 1 else f"busy.txt.{i}"
                (info_dir / f"{nm}.trashinfo").write_text(f"owner-{i}\n")
            busy = dl / "busy.txt"
            busy.write_text("busy")
            _, exh = run_helper(["trash-move", str(busy)], env)
            self.assertFalse(exh["ok"])
            self.assertEqual((info_dir / "busy.txt.trashinfo").read_text(), "owner-1\n")
            self.assertTrue(busy.exists())

    def test_drive_actions_reject_invalid_and_system_devices(self) -> None:
        for bad in ["; rm -rf /", "/etc/passwd", "/dev/../etc/shadow", "/dev/mapper/root"]:
            _, out = run_helper(["drive-eject", bad])
            self.assertFalse(out["ok"], f"must reject {bad}")
            _, out2 = run_helper(["drive-mount", bad])
            self.assertFalse(out2["ok"], f"must reject {bad}")


if __name__ == "__main__":
    unittest.main()
