# Space Lens

Visual disk treemap, safe user-space cleaner, Trash restore, and removable drive eject — built natively for the Omarchy shell.

![Space Lens preview](preview.png)

## Highlights

- **Calm bar indicator**: Shows free space (`󰋊 284G`), used percent, used space, or icon-only, paired with a slim capacity meter that shifts from your theme's accent to warning and urgent colors as disk fills.
- **USB & SD badge**: Automatically reacts to block-device hotplug events via `udevadm` (zero polling) and surfaces a compact `󰕓` chip whenever removable storage is attached.
- **Interactive Squarified Treemap (`Lens`)**: Colored dynamically from your active Omarchy theme (`colors.toml`) with automatic WCAG text contrast on both dark and light themes. Click folders to drill in with breadcrumbs, hover any tile or row for synchronized inspection, or right-click for **Open**, **Terminal**, **Copy path**, or **Move to Trash**.
- **Safe User-Space Cleanup (`Reclaim`)**: Reviewable breakdown of **Trash** (with per-item **Restore** and confirm-gated **Empty Trash**), regenerable **Build artifacts** (`node_modules`, Cargo `target`, `.venv`, `__pycache__`, etc.), **User caches** (`~/.cache`), and **Large files**. Everything moves to Trash first with an instant **Undo** toast.
- **Drives & Safe Eject (`Drives`)**: Deduplicated internal volumes (handling Omarchy's encrypted btrfs subvolumes cleanly) alongside removable USB/SD drives with one-click **Inspect**, **Open**, **Mount**, and **Safe Eject** (`udisksctl`).
- **Low overhead & localized**: Only lightweight `statvfs`/`lsblk` runs periodically; folder treemap and cleanup scans run strictly on demand when you open the panel. Follows Omarchy's live theme, motion (`omarchy toggle animations`), RTL mirroring, and display language (`en`, `da`, `de`, `es`, `fr`, `ja`, `pt-BR`).

## Install

```bash
omarchy plugin add https://github.com/yanntalhouarne/omarchy-space-lens --enable
```

Or pin it to a specific bar section:

```bash
omarchy plugin add https://github.com/yanntalhouarne/omarchy-space-lens --enable --section right
```

## Remove

```bash
omarchy plugin remove io.github.yanntalhouarne.space-lens
```

## Usage & Shortcuts

| Interaction | Action |
| --- | --- |
| **Left-click** bar widget | Open or close Space Lens |
| **Middle-click** bar widget | Refresh summary and active tab |
| **Right-click** bar widget | Jump straight to **Drives** (if USB attached) or **Reclaim** |
| **Click** treemap folder tile | Drill into folder |
| **Right-click** any tile | Inline actions (**Open**, **Terminal**, **Copy path**, **Trash**) |
| `1` / `2` / `3` | Switch between **Lens**, **Reclaim**, and **Drives** |
| `Backspace` | Navigate up one folder in **Lens** |
| `R` | Force-refresh active tab |
| `Esc` | Dismiss action bar / confirmation or close panel |

## Settings

Configure from Omarchy bar settings or `omarchy bar set io.github.yanntalhouarne.space-lens <key> <value>`:

| Key | Default | Description |
| --- | --- | --- |
| `barDisplay` | `"free"` | `"free"`, `"usedPct"`, `"used"`, or `"icon"` |
| `showBarMeter` | `true` | Show slim capacity bar beneath the readout |
| `showRemovableBadge` | `true` | Show USB chip beside readout when removable media is connected |
| `warnPercent` | `80` | Warning tint threshold (`50`–`95`) |
| `urgentPercent` | `92` | Urgent highlight threshold (`60`–`99`) |
| `scanRoot` | `""` | Starting folder for **Lens** (empty = `$HOME`) |
| `minLargeFileMB` | `100` | Minimum file size shown under **Large files** (`10`–`10240`) |
| `pollIntervalSec` | `60` | Lightweight free-space refresh interval in seconds (`10`–`600`) |
| `notifyOnAction` | `true` | Send desktop notifications on Trash, Restore, Mount, and Eject |

## Dependencies & Security

- **External dependencies**: None beyond tools preinstalled on Omarchy (`python3` stdlib, `lsblk`, `udevadm`, `gio`, `udisksctl`, `xdg-open`, `wl-copy`).
- **Network access**: None — 100% local and offline.
- **Privileges**: No sudo or pkexec is required. Space Lens operates strictly within user permissions and enforces protected-path guardrails (refusing to Trash `/`, `$HOME`, `~/.ssh`, `~/.gnupg`, `~/.config`, and standard XDG user folders).
- **UI safety**: All plugin text uses `Text.PlainText` via `PlainText.qml`, and dynamic strings sent to shared tooltips or notifications are neutralized against markup injection.

## Testing

```bash
node --test tests/space_model_test.mjs
python3 -m unittest discover -s tests -p '*_test.py' -v
omarchy plugin validate .
```

## License

[MIT](LICENSE)
