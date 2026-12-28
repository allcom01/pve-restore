# Proxmox VE – Automated PBS Restore (`pve-restore.sh`)

[![Lint Shell Scripts](https://github.com/allcom01/pve-restore/actions/workflows/shellcheck.yml/badge.svg)](https://github.com/allcom01/pve-restore/actions/workflows/shellcheck.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)

A lightweight Bash utility for **Proxmox VE (PVE)** to automatically restore the latest backups of QEMU/KVM virtual machines (`vm`) and LXC containers (`ct`) from a **Proxmox Backup Server (PBS)** storage.

## Features

- **Latest Snapshot Detection:** Automatically resolves the newest backup snapshot per VM/CT from your configured PBS storage (including nested namespaces).
- **Flexible Target Storage (`-s` / `--storage`):** Restore guests directly onto a different target storage pool than the original backup configuration.
- **Side-by-Side Restore via ID Offset (`-o` / `--id-offset`):** Add a numeric offset to restored guest IDs (e.g., `105` -> `10105`) to safely restore copies onto the same host without overwriting running originals.
- **Pre-Flight Safety Validation:** Verifies that the target storage exists and is `active` on the host before stopping or modifying any existing guests.
- **Interactive Menu & Batch Modes:** Pick guests via an interactive CLI menu (`-m`), pass specific IDs directly, or run unattended restores (`-b`) with include/exclude rules.
- **Dry-Run Mode (`-d` / `--dry-run`):** Preview every `qmrestore` and `pct restore` command before touching any disks.
- **Post-Restore Safety Checks:**
  - Stops running target guests cleanly before overwriting.
  - Disables `onboot` (`--onboot 0`) to prevent IP or service conflicts after restore.
  - Ejects leftover CD-ROM/ISO media on VMs.
  - Temporarily disables and re-enables LXC protection flags.
  - Automatically adjusts VM CPU types (`FALLBACK_CPU`) when migrating between Intel and AMD hosts.
- **Persistent Local Config:** Supports `/etc/pve-restore.conf` so local overrides survive `git pull` updates.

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
  -o, --id-offset <num>    Add numeric offset to restored guest IDs (default: 0)
  -m, --menu               Show interactive selection menu for backups
  -b, --batch              Run without confirmation prompt
  -d, --dry-run            Simulate restore workflow without making changes
  -h, --help               Show this help message
```

### Examples

```bash
**1. Interactive selection menu with dry-run preview:**
```bash
./pve-restore.sh -m -d
```

**2. Unattended batch restore onto a different storage pool:**
```bash
./pve-restore.sh -b -s local-zfs
```

**3. Restore specific guests to another storage on the same host without overwriting originals (using ID offset):**
```bash
./pve-restore.sh -s nvme-pool -o 10000 105 108
```

**4. Restore from a secondary PBS storage in batch mode:**
```bash
./pve-restore.sh -p pbs02-storage -s ceph-vm -b
```

## License

MIT License – see [LICENSE](LICENSE) for details.
