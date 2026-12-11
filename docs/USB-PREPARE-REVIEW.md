# USB prepare review (`03-prepare-usb.sh`)

Quick reference for the destructive first-time USB write step. For subsequent
incremental updates without rewriting partitions, use `scripts/04-update-usb.sh`.

## Pipeline (build host)

```text
01-fetch-offline-content.sh   # RHEL + EPEL + RPM Fusion + RKE2 + wheels + dep check; stops the container
02-build-kickstart-iso.sh     # generate ks + inject ISO
03-prepare-usb.sh             # this step (first full write)
04-update-usb.sh              # later incremental updates (mount-only; never rewrites partitions)
```

## Layout written by `scripts/03-prepare-usb.sh`

1. **Start of disk (~3.1 GB):** isohybrid installer ISO (`dd` of `out/rhel-8.10-airgap-ks.iso`)
2. **Remainder of disk (`LABEL=RHEL8OFFLINE`, ext4):**
   - `BaseOS/`, `AppStream/`, `CodeReadyBuilder/`, `EPEL/`, `RPMFusion/`, `RKE2/`, `python-wheels/`
   - `packages/`, `docs/`, target `scripts/`, `ks/ks.cfg`, `OFFLINE-INSTALL.md`, `README-ON-MEDIA.txt`
   - `docs/ROOT-HOME-README.md` (becomes `/root/README.md` on target)

## Built-in safety checks

- Refuses to write to the disk backing `/` (including LVM/dm-crypt parent devices).
- Warns if device transport is not `usb` or if partitions are currently mounted.
- Blocks real writes if reposync is active in the container or required trees are missing (unless `--allow-incomplete-repo`).
- Fixes the embedded hybrid GPT (`sgdisk -e`) before creating the multi-GB data partition and refuses to format any partition under 5 GiB.

## Flags

| Flag | Meaning |
|------|---------|
| `--dry-run` | Preflight + plan only (no root, no writes) |
| `--yes` | Skip interactive `YES` prompt |
| `--allow-incomplete-repo` | Proceed even if reposync is running or repo trees are partial |
| `--allow-stock-iso` | Fall back to `SOURCE_ISO` if custom kickstart ISO is missing |

## Usage

```bash
# Dry-run first
./scripts/03-prepare-usb.sh --dry-run /dev/sdb

# Real write (DESTRUCTIVE — type YES when prompted)
sudo ./scripts/03-prepare-usb.sh /dev/sdb
```
