#!/usr/bin/env python3
"""
Space Lens local filesystem, Trash, and removable-drive helper.

Zero external dependencies (Python 3 stdlib + stock Linux tools: lsblk, gio, udisksctl).
Zero network access. Zero elevated privileges. All destructive actions are restricted
strictly to non-protected paths inside the user's own home directory and prefer the
freedesktop Trash so deletions remain undoable.
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import urllib.parse
from pathlib import Path

CACHE_TTL_SEC = 120
MAX_SCAN_ENTRIES = 650_000
MAX_RESULT_ITEMS = 160
MAX_PATH_LEN = 1024
DEVICE_PATH_RE = re.compile(r"^/dev/[A-Za-z0-9._/-]{1,64}$")

VIRTUAL_PREFIXES = (
    "/proc",
    "/sys",
    "/dev",
    "/run",
    "/tmp",
    "/snap",
)

VIRTUAL_FSTYPES = {
    "proc",
    "sysfs",
    "devtmpfs",
    "devpts",
    "tmpfs",
    "cgroup",
    "cgroup2",
    "pstore",
    "securityfs",
    "debugfs",
    "tracefs",
    "configfs",
    "fusectl",
    "hugetlbfs",
    "mqueue",
    "autofs",
    "efivarfs",
    "bpf",
    "ramfs",
    "nsfs",
    "overlay",
    "squashfs",
    "zram",
    "swap",
}

SKIP_DIR_NAMES_FOR_RECLAIM = {
    ".git",
    ".hg",
    ".svn",
    ".snapshots",
    "Trash",
}

VIDEO_EXTS = {".mp4", ".mkv", ".mov", ".avi", ".webm", ".m4v", ".flv", ".wmv", ".ts"}
IMAGE_EXTS = {".png", ".jpg", ".jpeg", ".webp", ".gif", ".avif", ".heic", ".svg", ".raw", ".cr2", ".nef", ".dng", ".bmp", ".tiff", ".psd"}
AUDIO_EXTS = {".mp3", ".flac", ".wav", ".ogg", ".opus", ".m4a", ".aac", ".wma", ".aiff"}
ARCHIVE_EXTS = {".zip", ".tar", ".gz", ".tgz", ".bz2", ".xz", ".zst", ".7z", ".rar", ".iso", ".img", ".dmg", ".appimage"}
CODE_EXTS = {".py", ".js", ".ts", ".tsx", ".jsx", ".rs", ".go", ".c", ".cpp", ".h", ".hpp", ".qml", ".java", ".kt", ".rb", ".sh", ".json", ".toml", ".yaml", ".yml", ".sql", ".wasm"}
DOC_EXTS = {".pdf", ".doc", ".docx", ".xls", ".xlsx", ".ppt", ".pptx", ".odt", ".ods", ".md", ".txt", ".csv", ".epub", ".rtf"}


def emit(payload: dict, exit_code: int = 0) -> None:
    sys.stdout.write(json.dumps(payload, ensure_ascii=False, separators=(",", ":")))
    sys.stdout.write("\n")
    sys.stdout.flush()
    raise SystemExit(exit_code)


def home_dir() -> str:
    return os.path.realpath(os.path.expanduser("~"))


def trash_root() -> str:
    xdg_data = os.environ.get("XDG_DATA_HOME", "").strip()
    base = xdg_data if (xdg_data and os.path.isabs(xdg_data)) else os.path.join(home_dir(), ".local", "share")
    return os.path.join(base, "Trash")


def verify_trash_dirs() -> tuple[bool, str]:
    """Verify the user Trash directory hierarchy is real, owner-owned, and not symlink-redirected."""
    tr = trash_root()
    base = os.path.dirname(tr)
    uid = os.getuid()
    for label, path in (
        ("data directory", base),
        ("Trash directory", tr),
        ("Trash/files", os.path.join(tr, "files")),
        ("Trash/info", os.path.join(tr, "info")),
    ):
        try:
            st = os.lstat(path)
        except FileNotFoundError:
            continue
        except OSError as exc:
            return False, f"Cannot inspect {label}: {exc}"
        if stat.S_ISLNK(st.st_mode):
            return False, f"Refusing redirected {label} symlink"
        if not stat.S_ISDIR(st.st_mode):
            return False, f"{label} is not a directory"
        if st.st_uid != uid:
            return False, f"{label} is not owned by the current user"
    return True, ""


def cache_root() -> str:
    xdg_cache = os.environ.get("XDG_CACHE_HOME", "").strip()
    return xdg_cache if (xdg_cache and os.path.isabs(xdg_cache)) else os.path.join(home_dir(), ".cache")


def runtime_cache_dir() -> str:
    base = os.environ.get("XDG_RUNTIME_DIR", "").strip()
    if not base or not os.path.isdir(base):
        base = os.path.join(cache_root(), "space-lens")
    else:
        base = os.path.join(base, "space-lens")
    uid = os.getuid()
    try:
        st = os.lstat(base)
        if stat.S_ISLNK(st.st_mode) or not stat.S_ISDIR(st.st_mode) or st.st_uid != uid:
            return ""
    except FileNotFoundError:
        os.makedirs(base, mode=0o700, exist_ok=True)
        st = os.lstat(base)
        if stat.S_ISLNK(st.st_mode) or not stat.S_ISDIR(st.st_mode) or st.st_uid != uid:
            return ""
    except OSError:
        return ""
    try:
        os.chmod(base, 0o700)
    except OSError:
        pass
    return base


def validate_abs_path(raw: str) -> str | None:
    if not isinstance(raw, str):
        return None
    if "\x00" in raw or len(raw) == 0 or len(raw) > MAX_PATH_LEN:
        return None
    if any(ord(c) < 32 or ord(c) == 127 for c in raw):
        return None
    if not os.path.isabs(raw):
        return None
    parts = raw.split("/")
    if ".." in parts:
        return None
    normalized = os.path.normpath(raw)
    return normalized


def is_protected_path(target: str) -> bool:
    clean = validate_abs_path(target)
    if not clean:
        return True
    try:
        # Resolve parent symlinks without chasing a final symlink target
        parent = os.path.realpath(os.path.dirname(clean))
        resolved = os.path.normpath(os.path.join(parent, os.path.basename(clean)))
    except OSError:
        return True

    home = home_dir()
    if resolved == "/" or resolved == home:
        return True
    if not resolved.startswith(home + "/"):
        return True

    protected = {
        os.path.join(home, "Desktop"),
        os.path.join(home, "Documents"),
        os.path.join(home, "Downloads"),
        os.path.join(home, "Music"),
        os.path.join(home, "Pictures"),
        os.path.join(home, "Videos"),
        os.path.join(home, ".config"),
        os.path.join(home, ".config", "omarchy"),
        os.path.join(home, ".local"),
        os.path.join(home, ".local", "share"),
        os.path.join(home, ".local", "share", "Trash"),
        os.path.join(home, ".local", "state"),
        os.path.join(home, ".cache"),
        os.path.join(home, ".ssh"),
        os.path.join(home, ".gnupg"),
        os.path.join(home, ".pki"),
    }
    if resolved in protected:
        return True
    if resolved.startswith(os.path.join(home, ".ssh") + "/"):
        return True
    if resolved.startswith(os.path.join(home, ".gnupg") + "/"):
        return True
    # Also refuse trashing something already inside Trash
    tr = os.path.realpath(trash_root())
    if resolved == tr or resolved.startswith(tr + "/"):
        return True
    return False


def display_rel_home(path: str, home: str) -> str:
    if path == home:
        return "~"
    if path.startswith(home + "/"):
        return "~" + path[len(home):]
    return path


def classify_entry(name: str, is_dir: bool) -> str:
    low = name.lower()
    if is_dir:
        if low in {".cache", "cache", "caches", "thumbnails", "go-build", "__pycache__", ".pytest_cache", ".mypy_cache"}:
            return "caches"
        if low in {"work", "projects", "project", "src", "code", "dev", "repos", "github", "node_modules", "target", ".venv", "venv", ".cargo", ".rustup", ".npm", ".pnpm-store"}:
            return "code"
        if low in {"videos", "movies", "recordings", "clips"}:
            return "video"
        if low in {"pictures", "photos", "images", "screenshots", "wallpapers"}:
            return "media"
        if low in {"music", "audio", "podcasts", "samples"}:
            return "audio"
        if low in {"downloads", "archives", "isos", "backups"}:
            return "archives"
        if low in {"documents", "docs", "notes", "books", "papers", "desktop"}:
            return "documents"
        if low.startswith(".") or low in {"usr", "var", "etc", "lib", "boot", "opt"}:
            return "system"
        return "folder"
    _, ext = os.path.splitext(low)
    if ext in VIDEO_EXTS:
        return "video"
    if ext in IMAGE_EXTS:
        return "media"
    if ext in AUDIO_EXTS:
        return "audio"
    if ext in ARCHIVE_EXTS:
        return "archives"
    if ext in CODE_EXTS:
        return "code"
    if ext in DOC_EXTS:
        return "documents"
    return "file"


def statvfs_summary(path: str) -> tuple[int, int, int]:
    try:
        st = os.statvfs(path)
        total = int(st.f_frsize) * int(st.f_blocks)
        avail = int(st.f_frsize) * int(st.f_bavail)
        free_all = int(st.f_frsize) * int(st.f_bfree)
        used = max(0, total - free_all)
        return total, used, avail
    except OSError:
        return 0, 0, 0


def read_mount_exclusions(scan_target: str) -> set[str]:
    """Return mountpoints to skip when scanning scan_target to avoid double-counting or virtual FSes."""
    exclusions: set[str] = set()
    target_norm = os.path.normpath(scan_target)
    try:
        with open("/proc/self/mountinfo", "r", encoding="utf-8", errors="replace") as f:
            lines = f.readlines()
    except OSError:
        return exclusions

    target_source = None
    entries: list[tuple[str, str, str, str]] = []
    for line in lines:
        parts = line.split(" - ", 1)
        if len(parts) != 2:
            continue
        left = parts[0].split()
        right = parts[1].split()
        if len(left) < 5 or len(right) < 2:
            continue
        root_subvol = left[3]
        mp = left[4].replace("\\040", " ").replace("\\011", "\t")
        fstype = right[0]
        source = right[1]
        entries.append((mp, fstype, source, root_subvol))

    # Find longest-matching mountpoint for scan_target
    best_len = -1
    for mp, fstype, source, _ in entries:
        if target_norm == mp or (mp == "/" and target_norm.startswith("/")) or target_norm.startswith(mp + "/"):
            if len(mp) > best_len:
                best_len = len(mp)
                target_source = source

    seen_subvols: set[tuple[str, str]] = set()
    for mp, fstype, source, root_subvol in entries:
        if mp == target_norm:
            seen_subvols.add((source, root_subvol))
            continue
        if fstype in VIRTUAL_FSTYPES or fstype.startswith("fuse.gvfs") or fstype.startswith("fuse.portal"):
            exclusions.add(mp)
            continue
        if any(mp == vp or mp.startswith(vp + "/") for vp in VIRTUAL_PREFIXES):
            exclusions.add(mp)
            continue
        # Skip separate physical/network block devices mounted under scan_target
        if target_source and source != target_source:
            exclusions.add(mp)
            continue
        # Skip duplicate bind/top-level btrfs mounts of the same subvolume or snapshot trees
        if root_subvol == "/" and mp != "/" and fstype == "btrfs":
            exclusions.add(mp)
            continue
        if (source, root_subvol) in seen_subvols and mp != "/":
            exclusions.add(mp)
            continue
        seen_subvols.add((source, root_subvol))
    return exclusions


def dir_size_fast(root_path: str, deadline: float, seen_inodes: set[tuple[int, int]] | None = None,
                  exclusions: set[str] | None = None, budget: list[int] | None = None) -> tuple[int, int, bool]:
    """Iteratively sum apparent/allocated disk bytes without following symlinks."""
    total = 0
    files = 0
    partial = False
    stack = [root_path]
    if seen_inodes is None:
        seen_inodes = set()

    while stack:
        if time.monotonic() > deadline:
            return total, files, True
        cur = stack.pop()
        if exclusions and cur in exclusions:
            continue
        try:
            with os.scandir(cur) as it:
                for entry in it:
                    if budget is not None:
                        budget[0] -= 1
                        if budget[0] <= 0:
                            return total, files, True
                    try:
                        if entry.is_symlink():
                            continue
                        if entry.is_dir(follow_symlinks=False):
                            p = entry.path
                            if exclusions and p in exclusions:
                                continue
                            if entry.name == ".snapshots":
                                continue
                            stack.append(p)
                        else:
                            st = entry.stat(follow_symlinks=False)
                            if not stat.S_ISREG(st.st_mode):
                                continue
                            if st.st_nlink > 1:
                                key = (st.st_dev, st.st_ino)
                                if key in seen_inodes:
                                    continue
                                seen_inodes.add(key)
                            # st_blocks * 512 matches real allocated disk space (handles sparse files accurately)
                            sz = st.st_blocks * 512 if st.st_blocks > 0 else st.st_size
                            total += sz
                            files += 1
                    except OSError:
                        partial = True
        except OSError:
            partial = True
    return total, files, partial


def scan_cache_path(target: str) -> str:
    cdir = runtime_cache_dir()
    if not cdir:
        return ""
    digest = hashlib.sha256(target.encode("utf-8", errors="replace")).hexdigest()[:24]
    return os.path.join(cdir, f"scan-{digest}.json")


def clear_scan_caches() -> None:
    try:
        cdir = runtime_cache_dir()
        if not cdir:
            return
        for entry in os.scandir(cdir):
            if entry.is_symlink():
                continue
            if entry.name.startswith("scan-") and entry.name.endswith(".json"):
                try:
                    os.unlink(entry.path)
                except OSError:
                    pass
    except OSError:
        pass


def cmd_scan(raw_path: str, timeout_sec: float = 10.0, force: bool = False) -> dict:
    clean = validate_abs_path(raw_path)
    if not clean:
        return {"ok": False, "error": "Invalid directory path"}
    try:
        real = os.path.realpath(clean)
    except OSError as exc:
        return {"ok": False, "error": f"Cannot resolve path: {exc}"}
    if not os.path.isdir(real):
        return {"ok": False, "error": "Directory does not exist"}

    cpath = scan_cache_path(real)
    if not force and cpath:
        try:
            fd = os.open(cpath, os.O_RDONLY | os.O_NOFOLLOW)
            with os.fdopen(fd, "r", encoding="utf-8") as f:
                st = os.fstat(f.fileno())
                if stat.S_ISREG(st.st_mode) and time.time() - st.st_mtime <= CACHE_TTL_SEC:
                    cached = json.load(f)
                    if isinstance(cached, dict) and cached.get("ok") and cached.get("path") == real:
                        cached["cached"] = True
                        return cached
        except (OSError, ValueError):
            pass

    started = time.monotonic()
    deadline = started + max(1.0, min(timeout_sec, 25.0))
    exclusions = read_mount_exclusions(real)
    seen_inodes: set[tuple[int, int]] = set()
    budget = [MAX_SCAN_ENTRIES]

    items: list[dict] = []
    total_bytes = 0
    total_files = 0
    any_partial = False
    capped = False

    try:
        with os.scandir(real) as top_it:
            top_entries = list(top_it)
    except OSError as exc:
        return {"ok": False, "error": f"Permission denied or unreadable directory: {exc.strerror or exc}"}

    for entry in top_entries:
        if time.monotonic() > deadline or budget[0] <= 0:
            capped = True
            any_partial = True
            break
        try:
            if entry.is_symlink():
                continue
            p = entry.path
            if p in exclusions:
                continue
            if entry.is_dir(follow_symlinks=False):
                if entry.name == ".snapshots":
                    continue
                if any(p == vp for vp in VIRTUAL_PREFIXES):
                    continue
                child_count = 0
                try:
                    with os.scandir(p) as sub_it:
                        for _ in sub_it:
                            child_count += 1
                            if child_count >= 100_000:
                                break
                except OSError:
                    any_partial = True
                sz, fcnt, part = dir_size_fast(p, deadline, seen_inodes, exclusions, budget)
                if part:
                    any_partial = True
                if budget[0] <= 0 or time.monotonic() > deadline:
                    capped = True
                st = entry.stat(follow_symlinks=False)
                items.append({
                    "name": entry.name[:120],
                    "path": p,
                    "bytes": sz,
                    "isDir": True,
                    "partial": part,
                    "category": classify_entry(entry.name, True),
                    "childCount": child_count,
                    "mtime": int(st.st_mtime),
                })
                total_bytes += sz
                total_files += fcnt
            else:
                st = entry.stat(follow_symlinks=False)
                if not stat.S_ISREG(st.st_mode):
                    continue
                if st.st_nlink > 1:
                    key = (st.st_dev, st.st_ino)
                    if key in seen_inodes:
                        continue
                    seen_inodes.add(key)
                sz = st.st_blocks * 512 if st.st_blocks > 0 else st.st_size
                items.append({
                    "name": entry.name[:120],
                    "path": p,
                    "bytes": sz,
                    "isDir": False,
                    "partial": False,
                    "category": classify_entry(entry.name, False),
                    "childCount": 0,
                    "mtime": int(st.st_mtime),
                })
                total_bytes += sz
                total_files += 1
        except OSError:
            any_partial = True

    items.sort(key=lambda x: x["bytes"], reverse=True)
    vol_total, vol_used, vol_free = statvfs_summary(real)
    duration_ms = int((time.monotonic() - started) * 1000)

    result = {
        "ok": True,
        "path": real,
        "totalBytes": total_bytes,
        "fileCount": total_files,
        "durationMs": duration_ms,
        "cached": False,
        "capped": capped,
        "partial": any_partial,
        "volumeTotalBytes": vol_total,
        "volumeUsedBytes": vol_used,
        "volumeFreeBytes": vol_free,
        "items": items[:MAX_RESULT_ITEMS],
    }

    if not capped and cpath:
        tmp_path = ""
        try:
            fd, tmp_path = tempfile.mkstemp(dir=os.path.dirname(cpath), prefix=".scan-", suffix=".tmp")
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                json.dump(result, f, ensure_ascii=False, separators=(",", ":"))
            os.replace(tmp_path, cpath)
            tmp_path = ""
        except OSError:
            if tmp_path:
                try:
                    os.unlink(tmp_path)
                except OSError:
                    pass

    return result


def parse_trashinfo(info_path: str) -> tuple[str, str]:
    orig = ""
    deleted = ""
    try:
        fd = os.open(info_path, os.O_RDONLY | os.O_NOFOLLOW)
        with os.fdopen(fd, "r", encoding="utf-8", errors="replace") as f:
            st = os.fstat(f.fileno())
            if not stat.S_ISREG(st.st_mode):
                return "", ""
            for line in f:
                line = line.strip()
                if line.startswith("Path="):
                    orig = urllib.parse.unquote(line[5:])
                elif line.startswith("DeletionDate="):
                    deleted = line[13:23]
    except OSError:
        pass
    return orig, deleted


def collect_trash_quick() -> tuple[int, int]:
    safe, _ = verify_trash_dirs()
    if not safe:
        return 0, 0
    tr = trash_root()
    files_dir = os.path.join(tr, "files")
    if not os.path.isdir(files_dir):
        return 0, 0
    count = 0
    total = 0
    deadline = time.monotonic() + 0.35
    try:
        with os.scandir(files_dir) as it:
            for entry in it:
                count += 1
                if time.monotonic() > deadline:
                    continue
                try:
                    if entry.is_symlink():
                        continue
                    if entry.is_dir(follow_symlinks=False):
                        sz, _, _ = dir_size_fast(entry.path, deadline)
                        total += sz
                    else:
                        st = entry.stat(follow_symlinks=False)
                        total += st.st_blocks * 512 if st.st_blocks > 0 else st.st_size
                except OSError:
                    pass
    except OSError:
        pass
    return count, total


def cmd_reclaim(min_mb: int = 100, timeout_sec: float = 12.0) -> dict:
    started = time.monotonic()
    deadline = started + max(2.0, min(timeout_sec, 25.0))
    home = home_dir()
    now = time.time()
    min_bytes = max(10, min(min_mb, 10240)) * 1_000_000

    # 1. User Trash (with restore metadata)
    trash_items: list[dict] = []
    trash_total = 0
    tr = trash_root()
    tr_files = os.path.join(tr, "files")
    tr_info = os.path.join(tr, "info")
    trash_safe, _ = verify_trash_dirs()
    if trash_safe and os.path.isdir(tr_files):
        try:
            with os.scandir(tr_files) as it:
                for entry in it:
                    if time.monotonic() > deadline:
                        break
                    try:
                        is_dir = not entry.is_symlink() and entry.is_dir(follow_symlinks=False)
                        if is_dir:
                            sz, _, _ = dir_size_fast(entry.path, deadline)
                        else:
                            st = entry.stat(follow_symlinks=False)
                            sz = st.st_blocks * 512 if st.st_blocks > 0 else st.st_size
                        orig, deleted = parse_trashinfo(os.path.join(tr_info, entry.name + ".trashinfo"))
                        subtitle = display_rel_home(os.path.dirname(orig), home) if orig else "Trash"
                        st_e = entry.stat(follow_symlinks=False)
                        age_days = max(0, int((now - st_e.st_mtime) / 86400))
                        trash_total += sz
                        trash_items.append({
                            "id": "trash:" + entry.name,
                            "name": entry.name[:120],
                            "subtitle": subtitle[:120],
                            "path": entry.path,
                            "trashName": entry.name,
                            "originalPath": orig[:MAX_PATH_LEN],
                            "deletedAt": deleted,
                            "bytes": sz,
                            "kind": "trash",
                            "ageDays": age_days,
                            "isDir": is_dir,
                        })
                    except OSError:
                        pass
        except OSError:
            pass
    trash_items.sort(key=lambda x: x["bytes"], reverse=True)

    # 2. User Caches (~/.cache top directories)
    cache_items: list[dict] = []
    cache_total = 0
    cdir = cache_root()
    if os.path.isdir(cdir):
        try:
            with os.scandir(cdir) as it:
                for entry in it:
                    if time.monotonic() > deadline:
                        break
                    if entry.name == "space-lens":
                        continue
                    try:
                        if entry.is_symlink():
                            continue
                        is_dir = entry.is_dir(follow_symlinks=False)
                        if is_dir:
                            sz, _, _ = dir_size_fast(entry.path, deadline)
                        else:
                            st = entry.stat(follow_symlinks=False)
                            sz = st.st_blocks * 512 if st.st_blocks > 0 else st.st_size
                        if sz < 1_000_000:
                            continue
                        st_e = entry.stat(follow_symlinks=False)
                        age_days = max(0, int((now - st_e.st_mtime) / 86400))
                        cache_total += sz
                        cache_items.append({
                            "id": "cache:" + entry.path,
                            "name": entry.name[:120],
                            "subtitle": display_rel_home(entry.path, home)[:120],
                            "path": entry.path,
                            "bytes": sz,
                            "kind": "caches",
                            "ageDays": age_days,
                            "isDir": is_dir,
                        })
                    except OSError:
                        pass
        except OSError:
            pass
    cache_items.sort(key=lambda x: x["bytes"], reverse=True)

    # 3. Dev build artifacts + 4. Large files (single bounded walk inside $HOME)
    artifact_items: list[dict] = []
    artifact_total = 0
    large_items: list[dict] = []
    large_total = 0

    exclusions = read_mount_exclusions(home)
    cdir_real = os.path.realpath(cdir)
    tr_real = os.path.realpath(tr)
    local_share = os.path.realpath(os.path.join(home, ".local"))
    config_dir = os.path.realpath(os.path.join(home, ".config"))
    ssh_dir = os.path.realpath(os.path.join(home, ".ssh"))
    gnupg_dir = os.path.realpath(os.path.join(home, ".gnupg"))

    stack: list[tuple[str, int]] = [(home, 0)]
    max_depth = 5

    while stack and time.monotonic() <= deadline:
        cur, depth = stack.pop()
        if cur in exclusions:
            continue
        try:
            with os.scandir(cur) as it:
                entries = list(it)
        except OSError:
            continue

        sibling_names = {e.name for e in entries}
        for entry in entries:
            if time.monotonic() > deadline:
                break
            try:
                if entry.is_symlink():
                    continue
                p = entry.path
                name = entry.name
                if p in exclusions or p in (tr_real, ssh_dir, gnupg_dir):
                    continue
                if entry.is_dir(follow_symlinks=False):
                    if name in SKIP_DIR_NAMES_FOR_RECLAIM:
                        continue
                    if p in (cdir_real, local_share, config_dir):
                        continue
                    # Recognize safe regenerable build artifacts
                    is_artifact = False
                    if name in {"node_modules", "__pycache__", ".pytest_cache", ".mypy_cache", ".ruff_cache", ".next", ".nuxt", ".parcel-cache", ".turbo"}:
                        is_artifact = True
                    elif name == "target" and ("Cargo.toml" in sibling_names or "pom.xml" in sibling_names):
                        is_artifact = True
                    elif name in {".venv", "venv"} and (
                        "pyproject.toml" in sibling_names or "requirements.txt" in sibling_names or "setup.py" in sibling_names
                    ):
                        is_artifact = True
                    elif name in {"dist", "build"} and ("package.json" in sibling_names or "CMakeLists.txt" in sibling_names):
                        is_artifact = True

                    if is_artifact:
                        sz, _, _ = dir_size_fast(p, deadline)
                        if sz >= 5_000_000:
                            st_e = entry.stat(follow_symlinks=False)
                            age_days = max(0, int((now - st_e.st_mtime) / 86400))
                            artifact_total += sz
                            artifact_items.append({
                                "id": "art:" + p,
                                "name": name,
                                "subtitle": display_rel_home(cur, home)[:120],
                                "path": p,
                                "bytes": sz,
                                "kind": "artifacts",
                                "ageDays": age_days,
                                "isDir": True,
                            })
                        continue

                    if depth < max_depth and not (depth == 0 and name.startswith(".")):
                        stack.append((p, depth + 1))
                else:
                    st = entry.stat(follow_symlinks=False)
                    if not stat.S_ISREG(st.st_mode):
                        continue
                    sz = st.st_blocks * 512 if st.st_blocks > 0 else st.st_size
                    if sz >= min_bytes:
                        age_days = max(0, int((now - st.st_mtime) / 86400))
                        large_total += sz
                        large_items.append({
                            "id": "large:" + p,
                            "name": name[:120],
                            "subtitle": display_rel_home(cur, home)[:120],
                            "path": p,
                            "bytes": sz,
                            "kind": "large",
                            "ageDays": age_days,
                            "isDir": False,
                        })
            except OSError:
                pass

    artifact_items.sort(key=lambda x: x["bytes"], reverse=True)
    large_items.sort(key=lambda x: x["bytes"], reverse=True)

    groups = [
        {"id": "trash", "totalBytes": trash_total, "itemCount": len(trash_items), "items": trash_items[:40]},
        {"id": "artifacts", "totalBytes": artifact_total, "itemCount": len(artifact_items), "items": artifact_items[:40]},
        {"id": "caches", "totalBytes": cache_total, "itemCount": len(cache_items), "items": cache_items[:40]},
        {"id": "large", "totalBytes": large_total, "itemCount": len(large_items), "items": large_items[:40]},
    ]
    return {
        "ok": True,
        "totalReclaimableBytes": trash_total + artifact_total + cache_total + large_total,
        "durationMs": int((time.monotonic() - started) * 1000),
        "minLargeFileMB": min_mb,
        "groups": groups,
    }


def pick_primary_mountpoint(mountpoints: list[str] | None) -> str:
    if not mountpoints:
        return ""
    valid = [m for m in mountpoints if isinstance(m, str) and m.startswith("/")]
    if not valid:
        return ""
    if "/" in valid:
        return "/"
    for m in valid:
        if m.startswith("/run/media/") or m.startswith("/media/") or m.startswith("/mnt/"):
            return m
    if "/home" in valid:
        return "/home"
    if "/boot" in valid:
        return "/boot"
    non_internal = [m for m in valid if not m.startswith("/run/omarchy-boot") and not m.startswith("/var/")]
    if non_internal:
        return sorted(non_internal, key=len)[0]
    return sorted(valid, key=len)[0]


def list_drives() -> list[dict]:
    if not shutil.which("lsblk"):
        total, used, free = statvfs_summary("/")
        return [{
            "id": "/",
            "name": "System",
            "device": "",
            "parentDisk": "",
            "mountpoint": "/",
            "fstype": "",
            "transport": "",
            "model": "",
            "encrypted": False,
            "removable": False,
            "mounted": True,
            "isSystem": True,
            "totalBytes": total,
            "usedBytes": used,
            "freeBytes": free,
            "usedPercent": round((used / total) * 100, 1) if total else 0.0,
        }]

    try:
        proc = subprocess.run(
            [
                "lsblk", "-J", "-b",
                "-o", "NAME,KNAME,LABEL,FSTYPE,SIZE,FSAVAIL,FSUSED,MOUNTPOINTS,RM,HOTPLUG,TRAN,MODEL,TYPE,PATH",
            ],
            capture_output=True,
            text=True,
            timeout=4,
            check=False,
        )
        if proc.returncode != 0:
            return []
        data = json.loads(proc.stdout)
    except (OSError, ValueError, subprocess.SubprocessError):
        return []

    drives: list[dict] = []
    seen_ids: set[str] = set()

    def walk(node: dict, inherited: dict) -> None:
        ntype = str(node.get("type") or "")
        name = str(node.get("name") or "")
        fstype = str(node.get("fstype") or "")
        if ntype in {"loop", "rom"} or name.startswith("zram"):
            return

        dev_path = str(node.get("path") or (f"/dev/{name}" if name else ""))
        tran = str(node.get("tran") or inherited.get("tran") or "")
        model = str(node.get("model") or inherited.get("model") or "").strip()
        rm = bool(node.get("rm")) or bool(inherited.get("rm"))
        hotplug = bool(node.get("hotplug")) or bool(inherited.get("hotplug"))
        is_removable = rm or hotplug or tran.lower() in {"usb", "mmc", "firewire", "sd"}
        encrypted = bool(inherited.get("encrypted")) or fstype == "crypto_LUKS" or ntype == "crypt"
        parent_disk = dev_path if ntype == "disk" else str(inherited.get("parentDisk") or dev_path)

        children = node.get("children") or []
        next_inherited = {
            "tran": tran,
            "model": model,
            "rm": rm,
            "hotplug": hotplug,
            "encrypted": encrypted,
            "parentDisk": parent_disk,
        }
        if children:
            for ch in children:
                walk(ch, next_inherited)
            return

        if fstype in {"swap", "crypto_LUKS", "LVM2_member", "linux_raid_member"}:
            return

        mp = pick_primary_mountpoint(node.get("mountpoints"))
        mounted = bool(mp)
        # Skip unmounted internal partitions (recovery/ESP noise); always show unmounted removable filesystems
        if not mounted and (not is_removable or not fstype):
            return

        size_bytes = int(node.get("size") or 0)
        used_bytes = int(node.get("fsused") or 0)
        free_bytes = int(node.get("fsavail") or 0)
        if mounted:
            sv_total, sv_used, sv_free = statvfs_summary(mp)
            if sv_total > 0:
                size_bytes = sv_total
                used_bytes = sv_used
                free_bytes = sv_free

        label = str(node.get("label") or "").strip()
        is_system = mp in {"/", "/boot", "/boot/efi", "/efi"}
        if mp == "/":
            display_name = "System" if (not label or label == "omarchy-root-image") else label
        elif mp in {"/boot", "/boot/efi", "/efi"}:
            display_name = label or "EFI Boot"
        else:
            display_name = label or (os.path.basename(mp) if mp else (model or name))

        did = dev_path or mp
        if did in seen_ids:
            return
        seen_ids.add(did)

        pct = round((used_bytes / size_bytes) * 100, 1) if (mounted and size_bytes > 0) else 0.0
        drives.append({
            "id": did,
            "name": display_name[:80],
            "device": dev_path,
            "parentDisk": parent_disk,
            "mountpoint": mp,
            "fstype": fstype[:24],
            "transport": tran.lower()[:24],
            "model": model[:64],
            "encrypted": encrypted,
            "removable": is_removable and not is_system,
            "mounted": mounted,
            "isSystem": is_system,
            "totalBytes": max(0, size_bytes),
            "usedBytes": max(0, used_bytes),
            "freeBytes": max(0, free_bytes),
            "usedPercent": max(0.0, min(100.0, pct)),
        })

    for top in data.get("blockdevices") or []:
        walk(top, {})

    # Order: removable first when attached? Actually keep System first, then other internal, then removable
    drives.sort(key=lambda d: (0 if d["removable"] else (1 if d["mountpoint"] == "/" else 2), d["name"].lower()))
    return drives


def cmd_summary() -> dict:
    home = home_dir()
    total, used, free = statvfs_summary("/")
    pct = round((used / total) * 100, 1) if total > 0 else 0.0
    trash_count, trash_bytes = collect_trash_quick()
    drives = list_drives()
    return {
        "ok": True,
        "mountpoint": "/",
        "homeMountpoint": home,
        "totalBytes": total,
        "usedBytes": used,
        "freeBytes": free,
        "usedPercent": max(0.0, min(100.0, pct)),
        "trashCount": trash_count,
        "trashBytes": trash_bytes,
        "drives": drives,
    }


def cmd_trash_move(raw_path: str) -> dict:
    clean = validate_abs_path(raw_path)
    if not clean or is_protected_path(clean):
        return {"ok": False, "action": "trash-move", "error": "Protected or invalid path cannot be moved to Trash"}
    if not os.path.lexists(clean):
        return {"ok": False, "action": "trash-move", "error": "Item no longer exists"}

    deadline = time.monotonic() + 2.0
    try:
        if not os.path.islink(clean) and os.path.isdir(clean):
            sz, _, _ = dir_size_fast(clean, deadline)
        else:
            st = os.lstat(clean)
            sz = st.st_blocks * 512 if st.st_blocks > 0 else st.st_size
    except OSError:
        sz = 0

    safe, reason = verify_trash_dirs()
    if not safe:
        return {"ok": False, "action": "trash-move", "error": reason[:220]}

    before_names: set[str] = set()
    tr_files = os.path.join(trash_root(), "files")
    if os.path.isdir(tr_files):
        try:
            before_names = {e.name for e in os.scandir(tr_files)}
        except OSError:
            pass

    if shutil.which("gio"):
        try:
            proc = subprocess.run(
                ["gio", "trash", "--", clean],
                capture_output=True,
                text=True,
                timeout=30,
                check=False,
            )
            if proc.returncode != 0:
                err = (proc.stderr or proc.stdout or "gio trash failed").strip()
                return {"ok": False, "action": "trash-move", "error": err[:220]}
        except (OSError, subprocess.SubprocessError) as exc:
            return {"ok": False, "action": "trash-move", "error": str(exc)[:220]}
    else:
        # Standards-compliant freedesktop.org Trash fallback on the same filesystem
        tr_info = os.path.join(trash_root(), "info")
        try:
            os.makedirs(tr_files, mode=0o700, exist_ok=True)
            os.makedirs(tr_info, mode=0o700, exist_ok=True)
        except OSError as exc:
            return {"ok": False, "action": "trash-move", "error": str(exc)[:220]}
        safe_after, reason_after = verify_trash_dirs()
        if not safe_after:
            return {"ok": False, "action": "trash-move", "error": reason_after[:220]}

        base = os.path.basename(clean)
        encoded_orig = urllib.parse.quote(clean, safe="/")
        ts = time.strftime("%Y-%m-%dT%H:%M:%S")
        info_file = ""
        info_created = False
        dest_file = ""
        try:
            counter = 1
            fd = -1
            for _ in range(128):
                dest_name = base if counter == 1 else f"{base}.{counter}"
                counter += 1
                cand_dest = os.path.join(tr_files, dest_name)
                cand_info = os.path.join(tr_info, dest_name + ".trashinfo")
                if os.path.lexists(cand_dest) or os.path.lexists(cand_info):
                    continue
                try:
                    fd = os.open(cand_info, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
                except FileExistsError:
                    continue
                info_file = cand_info
                dest_file = cand_dest
                info_created = True
                break
            if not info_created or fd < 0:
                return {"ok": False, "action": "trash-move", "error": "Could not allocate unique Trash metadata entry"}
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                f.write(f"[Trash Info]\nPath={encoded_orig}\nDeletionDate={ts}\n")
            if os.path.lexists(dest_file):
                raise FileExistsError(f"Trash destination already exists: {os.path.basename(dest_file)}")
            shutil.move(clean, dest_file)
        except OSError as exc:
            if info_created and info_file:
                try:
                    os.unlink(info_file)
                except OSError:
                    pass
            return {"ok": False, "action": "trash-move", "error": str(exc)[:220]}

    created_name = ""
    if os.path.isdir(tr_files):
        try:
            after_names = {e.name for e in os.scandir(tr_files)}
            diff = sorted(after_names - before_names)
            if diff:
                created_name = diff[0]
        except OSError:
            pass

    clear_scan_caches()
    return {
        "ok": True,
        "action": "trash-move",
        "message": f"Moved {os.path.basename(clean)} to Trash",
        "freedBytes": sz,
        "trashName": created_name,
    }


def cmd_trash_restore(trash_name: str) -> dict:
    if not isinstance(trash_name, str) or not trash_name:
        return {"ok": False, "action": "trash-restore", "error": "Missing Trash item name"}
    if "/" in trash_name or "\x00" in trash_name or trash_name in {".", ".."}:
        return {"ok": False, "action": "trash-restore", "error": "Invalid Trash item name"}

    safe, reason = verify_trash_dirs()
    if not safe:
        return {"ok": False, "action": "trash-restore", "error": reason[:220]}

    tr = trash_root()
    src = os.path.join(tr, "files", trash_name)
    info = os.path.join(tr, "info", trash_name + ".trashinfo")
    if not os.path.lexists(src):
        return {"ok": False, "action": "trash-restore", "error": "Trash item no longer exists"}
    if os.path.islink(info):
        return {"ok": False, "action": "trash-restore", "error": "Refusing symlinked .trashinfo metadata"}

    orig, _ = parse_trashinfo(info)
    if orig and not orig.startswith(home_dir() + "/"):
        return {"ok": False, "action": "trash-restore", "error": "Refusing to restore outside home directory"}

    if shutil.which("gio"):
        uri = "trash:///" + urllib.parse.quote(trash_name, safe="")
        try:
            proc = subprocess.run(
                ["gio", "trash", "--restore", uri],
                capture_output=True,
                text=True,
                timeout=30,
                check=False,
            )
            if proc.returncode == 0:
                clear_scan_caches()
                return {"ok": True, "action": "trash-restore", "message": f"Restored {trash_name}"}
        except (OSError, subprocess.SubprocessError):
            pass

    if not orig:
        return {"ok": False, "action": "trash-restore", "error": "Original path missing from .trashinfo"}
    clean_orig = validate_abs_path(orig)
    if not clean_orig or not clean_orig.startswith(home_dir() + "/"):
        return {"ok": False, "action": "trash-restore", "error": "Invalid original restore destination"}
    if os.path.lexists(clean_orig):
        return {"ok": False, "action": "trash-restore", "error": "Destination already exists"}
    try:
        home = home_dir()
        dest_parent = os.path.dirname(clean_orig)
        ancestor = dest_parent
        while ancestor and not os.path.lexists(ancestor):
            parent_up = os.path.dirname(ancestor)
            if parent_up == ancestor:
                break
            ancestor = parent_up
        real_ancestor = os.path.realpath(ancestor) if ancestor else ""
        if real_ancestor != home and not real_ancestor.startswith(home + "/"):
            return {"ok": False, "action": "trash-restore", "error": "Refusing to restore through symlink outside home directory"}
        os.makedirs(dest_parent, exist_ok=True)
        real_parent = os.path.realpath(dest_parent)
        if real_parent != home and not real_parent.startswith(home + "/"):
            return {"ok": False, "action": "trash-restore", "error": "Refusing to restore through symlink outside home directory"}
        shutil.move(src, clean_orig)
        if os.path.lexists(info) and not os.path.islink(info):
            os.unlink(info)
    except OSError as exc:
        return {"ok": False, "action": "trash-restore", "error": str(exc)[:220]}

    clear_scan_caches()
    return {"ok": True, "action": "trash-restore", "message": f"Restored {os.path.basename(clean_orig)}"}


def cmd_trash_empty() -> dict:
    safe, reason = verify_trash_dirs()
    if not safe:
        return {"ok": False, "action": "trash-empty", "error": reason[:220]}

    gio_bin = shutil.which("gio")
    if not gio_bin:
        return {
            "ok": False,
            "action": "trash-empty",
            "error": "gio is required to empty Trash safely",
        }

    _, before_bytes = collect_trash_quick()
    try:
        proc = subprocess.run(
            [gio_bin, "trash", "--empty"],
            capture_output=True,
            text=True,
            timeout=60,
            check=False,
        )
    except (OSError, subprocess.SubprocessError) as exc:
        clear_scan_caches()
        _, after_bytes = collect_trash_quick()
        return {
            "ok": False,
            "action": "trash-empty",
            "error": str(exc)[:220],
            "freedBytes": max(0, before_bytes - after_bytes),
        }

    clear_scan_caches()
    after_count, after_bytes = collect_trash_quick()
    freed_bytes = max(0, before_bytes - after_bytes)

    if proc.returncode != 0:
        err = (proc.stderr or proc.stdout or "Failed to empty Trash").strip()
        if after_count > 0 and freed_bytes > 0:
            err = f"Partially emptied Trash ({after_count} item(s) remain): {err}"
        return {
            "ok": False,
            "action": "trash-empty",
            "error": err[:220],
            "freedBytes": freed_bytes,
        }

    if after_count > 0:
        return {
            "ok": False,
            "action": "trash-empty",
            "error": f"Trash could not be fully emptied ({after_count} item(s) remain)",
            "freedBytes": freed_bytes,
        }

    return {"ok": True, "action": "trash-empty", "message": "Trash emptied", "freedBytes": freed_bytes}


def validate_device_arg(dev: str) -> str | None:
    if not isinstance(dev, str) or not DEVICE_PATH_RE.match(dev):
        return None
    if ".." in dev or "//" in dev:
        return None
    return dev


def cmd_drive_mount(dev: str) -> dict:
    clean = validate_device_arg(dev)
    if not clean:
        return {"ok": False, "action": "drive-mount", "error": "Invalid block device path"}
    if not shutil.which("udisksctl"):
        return {"ok": False, "action": "drive-mount", "error": "udisksctl is not installed"}

    drives = list_drives()
    match = next((d for d in drives if d["device"] == clean and d["removable"]), None)
    if not match:
        return {"ok": False, "action": "drive-mount", "error": "Device is not a recognized removable drive"}

    try:
        proc = subprocess.run(
            ["udisksctl", "mount", "-b", clean, "--no-user-interaction"],
            capture_output=True,
            text=True,
            timeout=20,
            check=False,
        )
        if proc.returncode != 0:
            err = (proc.stderr or proc.stdout or "Mount failed").strip()
            return {"ok": False, "action": "drive-mount", "error": err[:220]}
        out = (proc.stdout or "").strip()
        mp = ""
        m = re.search(r"at\s+(/[^\n]+?)\.?\s*$", out)
        if m:
            mp = m.group(1)
        return {"ok": True, "action": "drive-mount", "message": f"Mounted {match['name']}", "mountpoint": mp}
    except (OSError, subprocess.SubprocessError) as exc:
        return {"ok": False, "action": "drive-mount", "error": str(exc)[:220]}


def cmd_drive_eject(dev: str) -> dict:
    clean = validate_device_arg(dev)
    if not clean:
        return {"ok": False, "action": "drive-eject", "error": "Invalid block device path"}
    if not shutil.which("udisksctl"):
        return {"ok": False, "action": "drive-eject", "error": "udisksctl is not installed"}

    drives = list_drives()
    match = next((d for d in drives if d["device"] == clean and d["removable"] and not d["isSystem"]), None)
    if not match:
        return {"ok": False, "action": "drive-eject", "error": "Only removable non-system drives can be ejected"}

    parent = match["parentDisk"]
    siblings = [d for d in drives if d["removable"] and not d["isSystem"] and (d["device"] == clean or (parent and d["parentDisk"] == parent))]

    for part in siblings:
        if part["mounted"]:
            try:
                proc = subprocess.run(
                    ["udisksctl", "unmount", "-b", part["device"], "--no-user-interaction"],
                    capture_output=True,
                    text=True,
                    timeout=25,
                    check=False,
                )
                if proc.returncode != 0:
                    err = (proc.stderr or proc.stdout or "Device is busy").strip()
                    return {"ok": False, "action": "drive-eject", "error": err[:220]}
            except (OSError, subprocess.SubprocessError) as exc:
                return {"ok": False, "action": "drive-eject", "error": str(exc)[:220]}

    # Attempt clean power-off on parent disk (non-fatal if hardware doesn't support power-off)
    if parent and validate_device_arg(parent):
        try:
            subprocess.run(
                ["udisksctl", "power-off", "-b", parent, "--no-user-interaction"],
                capture_output=True,
                text=True,
                timeout=15,
                check=False,
            )
        except (OSError, subprocess.SubprocessError):
            pass

    return {"ok": True, "action": "drive-eject", "message": f"Safe to remove {match['name']}"}


def main(argv: list[str]) -> None:
    if len(argv) < 2:
        emit({"ok": False, "error": "Missing subcommand"}, 2)
    cmd = argv[1]
    if cmd == "summary":
        emit(cmd_summary())
    elif cmd == "drives":
        emit({"ok": True, "drives": list_drives()})
    elif cmd == "scan":
        if len(argv) < 3:
            emit({"ok": False, "error": "Missing scan path"}, 2)
        force = "--force" in argv[3:]
        emit(cmd_scan(argv[2], force=force))
    elif cmd == "reclaim":
        min_mb = 100
        if len(argv) >= 3:
            try:
                min_mb = int(argv[2])
            except ValueError:
                min_mb = 100
        emit(cmd_reclaim(min_mb=min_mb))
    elif cmd == "trash-move":
        if len(argv) < 3:
            emit({"ok": False, "error": "Missing target path"}, 2)
        emit(cmd_trash_move(argv[2]))
    elif cmd == "trash-restore":
        if len(argv) < 3:
            emit({"ok": False, "error": "Missing Trash item name"}, 2)
        emit(cmd_trash_restore(argv[2]))
    elif cmd == "trash-empty":
        emit(cmd_trash_empty())
    elif cmd == "drive-mount":
        if len(argv) < 3:
            emit({"ok": False, "error": "Missing device path"}, 2)
        emit(cmd_drive_mount(argv[2]))
    elif cmd == "drive-eject":
        if len(argv) < 3:
            emit({"ok": False, "error": "Missing device path"}, 2)
        emit(cmd_drive_eject(argv[2]))
    else:
        emit({"ok": False, "error": f"Unknown subcommand: {cmd}"}, 2)


if __name__ == "__main__":
    main(sys.argv)
