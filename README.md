# Proxmox VE – Automated PBS Restore (`pve-restore.sh`)
![ShellCheck](https://github.com/allcom01/pve-restore/actions/workflows/lint.yml/badge.svg)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)

A lightweight Bash utility for **Proxmox VE (PVE)** to automatically restore the latest backups of QEMU/KVM virtual machines (`vm`) and LXC containers (`ct`) from a **Proxmox Backup Server (PBS)** storage.

## Features

- **Latest Snapshot Selection:** Automatically picks the newest backup snapshot per VM/CT from the specified PBS storage (including its configured namespace in `/etc/pve/storage.cfg`).
- **Flexible Selection Modes:**
  - **Interactive Menu (`-m`):** Lists all available guests with their local/PBS names and timestamps for manual selection.
    include/exclude rules.
  - **Flexible Storage Targeting**: Configure a default target storage via `/etc/pve-restore.conf` or override it on the fly via `-s` / `--storage`.
  - **Include Mode:** Pass specific VM/CT IDs via CLI arguments or `INCLUDE_IDS`.
  - **Exclude Mode:** Restore all guests except specified IDs (`EXCLUDE_IDS`) or regex name patterns (`EXCLUDE_NAME_PATTERN`).
- **Dry-Run Support (`-d`):** Preview every command (`qmrestore`, `pct restore`, config updates) without modifying existing guests.
- **Batch Mode (`-b`):** Skip interactive confirmation prompts for automated disaster recovery or staging workflows.
- **Post-Restore Safety & Hardware Checks:**
  - Stops running target VMs/CTs (and temporarily removes CT protection) before overwriting.
  - Disables `onboot` (autostart) on restored guests to prevent IP/service conflicts.
  - Re-enables container `protection` after LXC restore.
  - Ejects attached CD-ROM/ISO media from restored VMs.
  - Detects cross-vendor CPU mismatches (e.g. AMD EPYC config on an Intel Xeon host or vice versa) and falls back to `FALLBACK_CPU`.

---
## Example Output
![Proxmox restore direkct](docs/pve-restore-direct.png)
![Proxmox restore menu](docs/pve-restore-menu.png)
---

## Prerequisites

- Must be executed as `root` directly on a **Proxmox VE** host (`pvesm`, `qm`, `pct`, `lscpu` required).
- A configured PBS storage entry in `/etc/pve/storage.cfg` (e.g. `pbs` or `pbs02-storage`).

## Installation & Quick Start

Download the script directly onto your Proxmox node and make it executable:

```bash
wget -O /usr/local/bin/pve-restore.sh https://raw.githubusercontent.com/allcom01/pve-restore/main/pve-restore.sh 
chmod +x /usr/local/bin/pve-restore.sh 

*(Optional)* Copy the example configuration file to `/etc/pve-restore.conf` so your local settings persist across `git pull` updates:

```bash
cp pve-restore.conf.example /etc/pve-restore.conf
nano /etc/pve-restore.conf
```

Run it from anywhere:
```bash
pve-restore.sh -h
```

## Configuration

Settings are applied in the following order (later overrides earlier):

1. Built-in defaults at the top of `pve-restore.sh`
2. `/etc/pve-restore.conf` (if present)

| Variable | Default | Description |
| :--- | :--- | :--- |
| `PBS_STORAGE` | `"pbs"` | Default PBS storage ID (overridable via `-p`). |
| `TARGET_STORAGE` | `"local-lvm"` | Target PVE storage for restored disks/volumes. |
| `FALLBACK_CPU` | `"host"` | Fallback CPU model when host CPU vendor differs from VM config. |
| `INCLUDE_IDS` | `""` | Space-separated list of IDs to restore exclusively. |
| `EXCLUDE_IDS` | `"127 128 129 130 131"` | Space-separated IDs to skip when `INCLUDE_IDS` is empty. |
| `EXCLUDE_NAME_PATTERN` | `"vault"` | Case-insensitive extended regex to skip matching guest names/notes. |

## Usage

```text
Usage: ./pve-restore.sh [OPTIONS] [ID1 ID2 ...]

Options:
  -p, --pbs-storage <name> Specify PBS storage ID (default: pbs)
  -s, --storage <name>     Specify target storage ID for restore (default: local-lvm)
  -m, --menu               Show interactive selection menu for backups
  -b, --batch              Run without confirmation prompt
  -d, --dry-run            Simulate restore workflow without making changes
  -h, --help               Show this help message
```

### Examples

```bash
# Dry-run using storage 'pbs02-storage' with interactive menu
./pve-restore.sh -p pbs02-storage -m -d

# Interactive restore from default storage ('pbs')
./pve-restore.sh -m

# Restore specific IDs (101 and 105) from 'pbs02-storage'
./pve-restore.sh -p pbs02-storage 101 105

# Unattended batch restore of all non-excluded guests
./pve-restore.sh -p pbs02-storage -b
```

## License

MIT License – see [LICENSE](LICENSE) for details.
