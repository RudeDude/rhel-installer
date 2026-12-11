# Air-gapped RHEL 8.10 — operator guide (root home)

This file is installed as **`/root/README.md`** on the target system as early as possible:

1. **Kickstart `%post`** — embedded copy (works even before USB is mounted)
2. **Media install** — `install-airgap-helpers.sh` from USB / local mirror
3. **`airgap-setup-1-copy-mirror.sh` / `airgap-setup-2-install.sh`** — two-step first setup

Full copies of all air-gap documentation also live under:

| Location | When available |
|----------|----------------|
| `/root/README.md` | Kickstart / first helper install |
| `/root/airgap-docs/` | After helpers install from media (full doc set) |
| `/root/airgap-packages/` | Package list `.txt` files |
| `/var/lib/offline-repos/docs/` | After STEP 1 (`airgap-setup-1-copy-mirror`) |
| USB `docs/` and `OFFLINE-INSTALL.md` | Always on media |

USB label: **`RHEL8OFFLINE`**  
Local package mirror (after STEP 1): **`/var/lib/offline-repos`**

---

## First login checklist

### 1. USB keyboard / storage blocked? (`device is not authorized for usage`)

```bash
sudo authorize-offline-usb.sh
# Stops/disables USBGuard, authorizes USB, loads usbhid + usb_storage + uas
```

### 2. First-time setup — two scripts (do not run packages from the USB)

USB still inserted:

```bash
sudo authorize-offline-usb.sh          # if needed
sudo mount-offline-usb.sh
sudo bash /mnt/rhel8offline/scripts/airgap-setup-1-copy-mirror.sh
sudo umount /mnt/rhel8offline
# unplug the USB stick
```

Then from **local disk only** (long installs):

```bash
sudo airgap-setup-2-install.sh
# or: sudo /usr/local/sbin/airgap-setup-2-install.sh
# or: sudo bash /var/lib/offline-repos/scripts/airgap-setup-2-install.sh
```

Step 1 copies repos to `/var/lib/offline-repos`, installs helpers/docs, configures dnf.  
Step 2 must not run from the USB path (script would vanish mid-install).

### 3. Day-to-day package management (no USB)

```bash
sudo offline-repo-status.sh
sudo enable-offline-repos.sh    # rewrite local file:// repos if needed
sudo dnf install <package>
sudo dnf upgrade
```

Repo file: `/etc/yum.repos.d/offline-local.repo`  
(`file:///var/lib/offline-repos/{BaseOS,AppStream,CodeReadyBuilder,EPEL,RPMFusion,RKE2}`)

“System not registered” from subscription-manager is **expected offline** and harmless.

### 4. Incremental updates later

**Build host** (internet):

```bash
./scripts/01-fetch-offline-content.sh              # as needed (stops the container when done)
sudo ./scripts/04-update-usb.sh --repos --device /dev/sdX
# kickstart/helpers only (no partition writes):
# ./scripts/02-build-kickstart-iso.sh && sudo ./scripts/04-update-usb.sh --ks --device /dev/sdX
# full installer reimage (only if hybrid ISO must change): 03-prepare-usb.sh
```

**Target**:

```bash
sudo authorize-offline-usb.sh
sudo mount-offline-usb.sh
sudo update-target-repo-from-usb.sh    # refreshes mirror + helpers + docs
sudo dnf upgrade
```

### 5. GRUB menu waits forever (no auto timeout)

Hardened / STIG images often set `GRUB_TIMEOUT=-1`. Fix (already applied by kickstart / airgap-setup-2):

```bash
sudo configure-grub-timeout.sh        # default 5 seconds
# or:  sudo configure-grub-timeout.sh 10
sudo reboot
```

### 6. Python / pipx (offline wheels)

```bash
python3.11 -m pip install --no-index \
  --find-links=/var/lib/offline-repos/python-wheels \
  -r /var/lib/offline-repos/python-wheels/requirements.txt
```

(Already done by airgap-setup-2-install for packages in `python-wheels/requirements.txt`.)

---

## Commands installed on the target

All under **`/usr/local/sbin/`** (on `PATH` for root). Also kept under
`/usr/local/share/airgap/scripts/` and `/var/lib/offline-repos/scripts/`.

| Command | Purpose |
|---------|---------|
| `airgap-common.sh` | Shared library sourced by target helpers (not run alone) |
| `authorize-offline-usb.sh` | USBGuard off + authorize HID/storage |
| `mount-offline-usb.sh` | Mount offline USB (probes LABEL, UUID, PARTLABEL, and USB content) |
| `enable-offline-repos.sh` | Point dnf at **local** mirror (or USB if no local yet) |
| `offline-repo-status.sh` | Show mirror paths/sizes + helper/doc presence |
| `update-target-repo-from-usb.sh` | Incremental USB → local mirror sync + helper refresh |
| `airgap-setup-1-copy-mirror.sh` | Step 1: USB → local mirror + helpers (run from USB) |
| `airgap-setup-2-install.sh` | Step 2: dnf/GUI/wheels from local disk only |
| `install-airgap-helpers.sh` | Re-install helpers/docs from a media path |
| `configure-grub-timeout.sh` | Fix GRUB menu waiting forever (STIG `timeout=-1`) |

---

## Documentation index (everything shipped to the air-gap)

| Doc | On media | On target after helpers / airgap-setup |
|-----|----------|----------------------------------------|
| **This guide** (`ROOT-HOME-README.md`) | `docs/ROOT-HOME-README.md` | **`/root/README.md`** + `/root/airgap-docs/` |
| Offline ops (detail) | `docs/OFFLINE-INSTALL.md`, partition root | `/root/airgap-docs/OFFLINE-INSTALL.md` |
| **Default installed software** | `docs/INSTALLED-SOFTWARE-MANIFEST.md` | `/root/airgap-docs/` (flat RPM + Python lists) |
| Adding packages | `docs/ADDING-PACKAGES.md` | `/root/airgap-docs/` |
| Package name notes | `docs/PACKAGE-NOTES.md` | `/root/airgap-docs/` |
| **STIG / fapolicyd third-party tools** | `docs/STIG-THIRD-PARTY-TOOLS.md` | `/root/airgap-docs/` |
| USB prepare (build host) | `docs/USB-PREPARE-REVIEW.md` | `/root/airgap-docs/` |
| Project overview | `docs/PROJECT-README.md` (from repo README) | `/root/airgap-docs/` |
| Media splash | `README-ON-MEDIA.txt` | `/root/airgap-docs/` |
| Package lists | `packages/*.txt` | `/root/airgap-packages/`, share, local mirror |
| Kickstart used | `ks/ks.cfg` | `/var/lib/offline-repos/ks/ks.cfg` |
| Kickstart log | — | `/root/ks-post.log` |
| Short pointer | — | `/root/README-OFFLINE-REPOS.txt` (points here) |

Also on USB root: `OFFLINE-INSTALL.md`, `README-ON-MEDIA.txt`.

### Package lists (what was planned for this media)

Manual (not auto-installed) RPMs on the offline mirror:

```bash
# Container stack — packages/available-manual.txt
sudo dnf install podman-docker podman buildah skopeo containernetworking-plugins

# RKE2 (Rancher mirror under /var/lib/offline-repos/RKE2) — packages/rke2-extra.txt
sudo dnf install rke2-server    # or: rke2-agent
```

Ansible (`ansible-core` + EPEL `ansible`) is installed by `airgap-setup-2-install.sh`.

Third-party CLIs in `binary-tools.txt` (kubectl, helm + helm-diff, helmfile, k9s, …) are
installed to `/usr/local/bin` by `airgap-setup-2-install.sh` and trusted with fapolicyd.
Re-run after a USB update: `sudo install-binary-tools.sh`.
As root use **`sudo -i`**: sudo's `secure_path` has no `/usr/local/bin`, so `sudo helm` fails.
Other tools: install under `/usr/local` or `/opt`, then trust with fapolicyd —
see **`STIG-THIRD-PARTY-TOOLS.md`**.

```text
/root/airgap-packages/required.txt
/root/airgap-packages/available-manual.txt   # on mirror only; dnf install yourself
/root/airgap-packages/recommended.txt        # includes ansible-core
/root/airgap-packages/epel-extra.txt         # includes ansible (collections)
/root/airgap-packages/rpmfusion-extra.txt    # ffmpeg, gstreamer codecs, vlc, exfat
/root/airgap-packages/rke2-extra.txt         # mirrored only — dnf install rke2-server|agent
/root/airgap-packages/binary-tools.txt       # kubectl, helm, helm-diff, … (auto-installed)
/root/airgap-packages/python-extra.txt
/root/airgap-packages/groups.txt
```

(Same files under `/var/lib/offline-repos/packages/` after copy.)

---

## Layout after first-time airgap setup

```text
/var/lib/offline-repos/
  BaseOS/  AppStream/  CodeReadyBuilder/  EPEL/  RPMFusion/  RKE2/
  python-wheels/
  packages/  docs/  scripts/  ks/
  OFFLINE-INSTALL.md

/usr/local/sbin/                 # helpers above
/usr/local/share/airgap/
  scripts/  packages/
/root/README.md                  # this file
/root/airgap-docs/               # full doc set (incl. OFFLINE-INSTALL.md)
/root/airgap-packages/           # package list copies
/root/README-OFFLINE-REPOS.txt   # short pointer → this file
/etc/yum.repos.d/offline-local.repo
/etc/motd.d/99-airgap
```

---

## Troubleshooting

| Symptom | Action |
|---------|--------|
| dmesg: not authorized for usage | `sudo authorize-offline-usb.sh` |
| No USB keyboard | Same; USBGuard must be stopped |
| `dnf` wants network | `sudo enable-offline-repos.sh` |
| Missing htop etc. | Need EPEL under local mirror |
| Missing ffmpeg / vlc / exfat | Need RPMFusion under local mirror (`offline-repo-status.sh`) |
| Missing pipx / Python wheels | Need `python-wheels/` + python3.11 |
| Disk full during copy | Free ~35GB+ or `LOCAL_REPO_ROOT=/big/fs` |
| Helpers/docs missing | `sudo install-airgap-helpers.sh /var/lib/offline-repos` (or USB path) |
| GRUB kernel menu never auto-boots | STIG often sets `GRUB_TIMEOUT=-1`. Run: `sudo configure-grub-timeout.sh` (default 5s), then reboot |
| `mount -L RHEL8OFFLINE` fails; only small parts | Offline-repo partition missing. Build host: reimage with `03-prepare-usb` (`04-update-usb` never rewrites partitions). Or mount UUID from `blkid` |

---

*Generated for air-gap RHEL 8.10 custom installer media. Keep this file with the system.*
