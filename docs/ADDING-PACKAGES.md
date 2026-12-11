# Adding packages after the initial offline sync

There are two different problems people mix up:

1. **Remember to install the package** on the air-gapped machine (kickstart `%post` / `airgap-setup-2-install.sh`)
2. **Have the RPM (and deps) on the USB** so offline `dnf install` can succeed

For packages already in your mirrored **BaseOS / AppStream / CRB** trees, (2) is already done.  
For packages only in **EPEL**, **RPM Fusion**, or **RKE2**, add them to the matching list file and run the fetch script.

**Auto-install vs available-only:**

| List | Auto-installed by `airgap-setup-2-install.sh`? |
|------|-----------------------------------------------------|
| `required.txt`, `recommended.txt` | Yes |
| `epel-extra.txt`, `rpmfusion-extra.txt` | Yes |
| `python-extra.txt` | Yes (via offline wheels + pip) |
| `available-manual.txt` | **No** — verified by `--only-check`; operator runs `dnf install` when needed |
| `rke2-extra.txt` | **No** — mirrored & verified only; `sudo dnf install rke2-server` / `rke2-agent` when needed |
| `binary-tools.txt` | Yes — third-party CLIs (kubectl, helm, helm-diff, …) via `install-binary-tools.sh` (§C2) |

**Flat default-install lists** (RPM names + Python apps + binary CLI tools — not the full mirror):  
`docs/INSTALLED-SOFTWARE-MANIFEST.md` — `./scripts/lib/generate-installed-manifest.sh` (also run from kickstart generation).

Container stack examples in `available-manual.txt`: `podman-docker`, `podman`, `buildah`, `skopeo`, `containernetworking-plugins`, plus optional `runc` / `crun` / `slirp4netns` / `fuse-overlayfs`.

## Common RHEL / EPEL package name examples

| Wanted | RHEL / EPEL package | Already on media? |
|--------|---------------------|-------------------|
| htop | `htop` | **EPEL only** (not in BaseOS/AppStream/CRB) |
| nload | `nload` | **EPEL only** |
| rsync | `rsync` | Yes — BaseOS (already in `required.txt`) |
| sshd | `openssh-server` (+ `openssh`, `openssh-clients`) | Yes — BaseOS; usually preinstalled on Server images |

Kickstart already enables the `sshd` **service** when the package is present (`services --enabled=sshd,...`).

## A. Add a package that is already in BaseOS / AppStream / CRB

No re-download of the whole repo is required.

1. Append the **real RPM name** to a list file:
   - `packages/required.txt` — always installed in generated kickstart `%post` / intended baseline
   - `packages/recommended.txt` — when `INCLUDE_RECOMMENDED=yes` in `config.env`
2. Target install picks up list files automatically (`airgap-setup-2-install.sh` reads `packages/*.txt` from the local mirror).
3. Rebuild kickstart (and ISO if you inject it):

   ```bash
   ./scripts/02-build-kickstart-iso.sh
   ```

4. On next USB write, the updated `ks.cfg` is copied automatically. The RPM is already under `out/offline-repo/`.

5. On an **already installed** air-gapped host (USB inserted):

   ```bash
   sudo enable-offline-repos.sh    # or mount LABEL=RHEL8OFFLINE and point dnf at file:// repos
   sudo dnf install <package>
   ```

### How to discover the correct name

On a registered RHEL 8 machine or inside `rhel8-reposync`:

```bash
dnf search htop
dnf provides '*/bin/nload'
dnf info rsync openssh-server
```

## B. Add a package that is only in EPEL (htop, nload, …)

1. Add the name to `packages/epel-extra.txt` (one per line).
2. With the registered reposync container running:

   ```bash
   ./scripts/01-fetch-offline-content.sh
   ```

   Builds:

   ```text
   out/offline-repo/EPEL/
     Packages/*.rpm
     repodata/
   ```

3. Push to USB: `sudo ./scripts/04-update-usb.sh --repos --device /dev/sdX` (or `03-prepare-usb.sh` for first-time write).
4. On the installed system with offline repos enabled: `sudo dnf install htop nload …`

> Full EPEL “Everything” is large. Prefer **targeted** downloads.

## B2. Add a package from RPM Fusion (ffmpeg, codecs, …)

1. Add the name to **`packages/rpmfusion-extra.txt`**.
2. Run the fetch script (handles CRB, EPEL, and RPM Fusion in one pass):

   ```bash
   ./scripts/01-fetch-offline-content.sh     # fetches RHEL+EPEL+Fusion+RKE2+wheels
   ```

   Builds:

   ```text
   out/offline-repo/RPMFusion/
     Packages/*.rpm
     repodata/
     INVENTORY.txt
   ```

   `Packages/` holds exactly what the list needs beyond the RHEL and EPEL trees: deps
   already there are not downloaded again, RPMs already in `Packages/` are reused, and
   ones the list no longer needs (older versions) are dropped.

3. Push to USB: `sudo ./scripts/04-update-usb.sh --repos --device /dev/sdX`
4. On the target (after local mirror copy): `sudo dnf install ffmpeg`  
   (or re-run `airgap-setup-2-install.sh` which installs `rpmfusion-extra.txt`)

Optional: `RPMFUSION_SKIP_NONFREE=1` for free-only. Default enables free + nonfree release repos.
Turning it on later removes the nonfree release from the container, and the next fetch
drops nonfree RPMs from `RPMFusion/Packages`.

## C. Add a Python package with no RPM (pipx, …) — pre-staged wheels

1. Add the requirement to **`packages/python-extra.txt`** (pip syntax; one per line), e.g. `pipx` or `requests==2.31.0`.
2. On the **connected build host**:

   ```bash
   ./scripts/01-fetch-offline-content.sh
   ```

   This runs `pip download` **with full dependency resolution** (never `--no-deps`),
   optionally stages `pip`/`setuptools`/`wheel`, then **verifies** offline install:

   ```bash
   pip install --no-index --find-links=python-wheels -r requirements.txt --dry-run
   # (runs in a temp python3.11 venv when python3.11 is installed on the build host;
   #  otherwise falls back to checking filename coverage for requirements.txt)
   ```

   Config in `config.env` (optional):

   ```bash
   PYTHON_EXTRA_FILE="packages/python-extra.txt"
   PYTHON_WHEEL_DIR="out/offline-repo/python-wheels"
   PYTHON_PIP="python3 -m pip"
   PYTHON_TARGET_VERSION="311"          # match RHEL python3.11 tags
   PYTHON_INCLUDE_PIP_BOOTSTRAP="yes"
   PYTHON_VERIFY_OFFLINE="yes"
   ```

3. Ensure RHEL media includes a modern interpreter (in `required.txt`):

   - `python3.11`, `python3.11-pip`, `python3.11-setuptools`  
     (base `python3` on RHEL 8 is often 3.6 — too old for modern pipx)

4. On the air-gapped host (using the local mirror after Step 1):

   ```bash
   sudo dnf install python3.11 python3.11-pip
   python3.11 -m pip install --no-index \
     --find-links=/var/lib/offline-repos/python-wheels \
     -r /var/lib/offline-repos/python-wheels/requirements.txt
   # (Or use /mnt/rhel8offline/python-wheels if installing directly from mounted USB)
   ```

   `airgap-setup-2-install.sh` does this automatically when `python-wheels/` is on the media.

> Compiled extensions need manylinux wheels matching the target; pure-Python packages (like pipx) stage cleanly as `py3-none-any.whl`.

## C2. Add a third-party CLI with no RPM (kubectl, helm, helm plugins, …)

1. Add one line to **`packages/binary-tools.txt`**:

   ```text
   # name     version  kind         sha256      url
   kubectl    1.33.5   bin          <sha256>    https://dl.k8s.io/release/v1.33.5/bin/linux/amd64/kubectl
   ```

   | Column | Meaning |
   |--------|---------|
   | `name` | Command name; installed as `/usr/local/bin/<name>`. |
   | `kind` | `bin` (bare binary), `tar.gz` / `zip` (binary inside an archive), `helm-plugin` (tarball with `<dir>/plugin.yaml`). |
   | `sha256` | The project's published checksum for that asset. |
   | `member` | Optional 6th column, archives only: file name inside the archive if it differs from `name`. |

2. Build host: `./scripts/01-fetch-offline-content.sh` (or `./scripts/lib/fetch-binary-tools.sh`). Downloads to `out/offline-repo/binary-tools/`, rejects sha256 mismatches, prunes old versions.
3. Push to USB: `sudo ./scripts/04-update-usb.sh --repos --device /dev/sdX`
4. Target: `airgap-setup-2-install.sh` installs on first setup. After an update: `sudo update-target-repo-from-usb.sh && sudo install-binary-tools.sh`.

`install-binary-tools.sh` re-checks each sha256, installs `root:root 0755`, rebuilds `/etc/fapolicyd/trust.d/airgap-binary-tools`, and fails if any tool does not run.

Do not list a tool that is also installed by RPM (e.g. `jq`).

### Helm plugins (helm-diff)

- Extracted to `/usr/local/share/helm/plugins/<dir>`. Install hooks are not run (helm-diff's would download from GitHub); the release tarball already contains the binary.
- `/etc/profile.d/airgap-binary-tools.sh` sets `HELM_PLUGINS` for login shells unless already set, and adds `/usr/local/bin` to `PATH`.
- Root gets a symlink in `/root/.local/share/helm/plugins/`, because sudo drops `HELM_PLUGINS`.
- Non-login shells (`ssh host helmfile apply`) need `HELM_PLUGINS=/usr/local/share/helm/plugins` set explicitly.
- `helm plugin install` as non-root fails (root-owned directory); add plugins to `binary-tools.txt`.
- Check: `helm plugin list`, `helm diff version`.

### sudo

RHEL's sudo `secure_path` has no `/usr/local/bin`, and this project does not change it.

| Command | Works? |
|---------|--------|
| `sudo helm …` | No (`command not found`) |
| `sudo /usr/local/bin/helm …` | Yes |
| `sudo /usr/local/bin/helmfile …` | No (helmfile finds `helm` via `PATH`) |
| `sudo -i`, then `helmfile apply` | Yes |

### fapolicyd

Default rules let root execute untrusted files, so verify trust as a regular user: `su - someuser -c 'helm version'`. Denials appear in `journalctl -u fapolicyd` as `dec=deny_audit perm=execute`.

## D. Refresh security updates later (re-sync)

When you want newer errata on the stick:

```bash
# Reuses the stopped rhel8-reposync container; dnf reposync -n fetches newer packages into out/offline-repo/
./scripts/01-fetch-offline-content.sh
# Optional snapshot of repo sizes / RPM counts:
./scripts/status-reposync.sh
sudo ./scripts/04-update-usb.sh --repos --device /dev/sdb   # incremental update only
```

You do **not** need to change package lists just to pick up newer NEVRAs of packages you already install by name.

## E. Checklist for “I thought of another tool”

| Step | Action |
|------|--------|
| 1 | Is it an **RPM** or a **PyPI** package? |
| 2a | RPM in BaseOS/AppStream/CRB? → `required.txt` / `recommended.txt` (or `available-manual.txt` for manual install) |
| 2b | RPM only in EPEL? → `epel-extra.txt` → `./scripts/01-fetch-offline-content.sh` |
| 2c | RPM only in RPM Fusion? → `rpmfusion-extra.txt` → `./scripts/01-fetch-offline-content.sh` |
| 2d | Rancher RKE2 RPM? → `rke2-extra.txt` → `./scripts/01-fetch-offline-content.sh` |
| 2e | PyPI only? → `python-extra.txt` → `./scripts/01-fetch-offline-content.sh` |
| 2f | Upstream binary / tarball / Helm plugin only? → `binary-tools.txt` (§C2) → `./scripts/01-fetch-offline-content.sh` |
| 3 | `./scripts/01-fetch-offline-content.sh --only-check` for RPMs |
| 4 | Update USB offline partition (`sudo ./scripts/04-update-usb.sh --repos --device /dev/sdX`) |
| 5 | Install offline (`dnf` and/or `python3.11 -m pip --no-index …`) |

## Will offline `dnf install` get all dependencies?

**Usually yes**, if the package exists in your offline trees and those trees are complete for that channel:

| Source | How deps are covered |
|--------|----------------------|
| BaseOS / AppStream / CRB | Full newest-only `reposync` mirrors the whole repo, so normal RPM dependencies for packages in those repos should resolve from the same media. |
| EPEL (targeted) | `lib/fetch-epel.sh` resolves the full dependency closure of the listed EPEL packages and stores the RPMs not already in BaseOS/AppStream/CRB under `out/offline-repo/EPEL/`. Only RPMs missing from those trees are downloaded. Older RPMs stay, because the RPM Fusion and RKE2 stages count on what EPEL already holds. On the target, enable all offline repos together so dnf can take a dep from any of them. |
| RPM Fusion (targeted) | `lib/fetch-rpmfusion.sh` resolves the closure with EPEL + CRB enabled and stores the RPMs not already in the RHEL/EPEL trees under `out/offline-repo/RPMFusion/`, downloading only the missing ones. |
| RKE2 (targeted) | `lib/fetch-rke2.sh` resolves from `rpm.rancher.io` + RHEL repos and stores the RPMs not already in the RHEL/EPEL trees under `out/offline-repo/RKE2/`, downloading only the missing ones (manual `dnf install rke2-server` / `rke2-agent`). |

Caveats:

- The package name must actually exist on the media. Verified gaps:
  - **`ntpdate`**: not in RHEL 8 — use **chrony** (removed from our lists).
  - **`pipx`**: no RPM on RHEL 8 **or EPEL 8** — stage via **`packages/python-extra.txt`** + **`01-fetch-offline-content.sh`**.
- Modular streams / weak deps can still surprise you.
- **`Server with GUI`** pulls a large comps set — covered only because AppStream was fully mirrored.
- Always enable **all** offline repos when installing (RHEL + EPEL).

### How to verify with DNF (recommended)

On the **build host**, with the `rhel8-reposync` container and trees under `out/offline-repo/`:

```bash
./scripts/01-fetch-offline-content.sh --only-check
# Optional heavy check:
CHECK_GUI_GROUP=1 ./scripts/01-fetch-offline-content.sh --only-check
```

That points dnf at **only** `file:///repo/{BaseOS,AppStream,CodeReadyBuilder,EPEL,RPMFusion,RKE2}` (no CDN) and runs `dnf install --downloadonly` for `required.txt`, `recommended.txt`, `epel-extra.txt`, `rpmfusion-extra.txt`, `available-manual.txt`, and `rke2-extra.txt`. Exit 0 means the full dependency closure is available offline.

On an **installed air-gapped system** (USB mounted):

```bash
sudo enable-offline-repos.sh
sudo dnf install --downloadonly -y htop nload wireshark gitk java-17-openjdk-devel …
# or:
sudo dnf install --assumeno htop   # shows the transaction; look for "No match" / "nothing provides"
```

## Files involved

| File | Role |
|------|------|
| `packages/required.txt` | Baseline package names for kickstart generation |
| `packages/recommended.txt` | Optional extras (`INCLUDE_RECOMMENDED`) |
| `packages/epel-extra.txt` | EPEL RPMs → `out/offline-repo/EPEL` |
| `packages/rpmfusion-extra.txt` | RPM Fusion RPMs → `out/offline-repo/RPMFusion` |
| `packages/rke2-extra.txt` | Rancher RKE2 RPMs → `out/offline-repo/RKE2/` (manual install) |
| `packages/python-extra.txt` | PyPI names → wheels in `out/offline-repo/python-wheels` |
| `packages/binary-tools.txt` | Third-party CLIs → `out/offline-repo/binary-tools/` (auto-installed) |
| `packages/groups.txt` | Extra comps groups (used when `KS_INSTALL_MODE=packages`) |
| `scripts/01-fetch-offline-content.sh` | RHEL + EPEL + RPM Fusion + RKE2 + wheels + binary tools + dep check; stops the container |
| `scripts/02-build-kickstart-iso.sh` | Builds `out/ks.cfg` + custom boot ISO |
| `scripts/03-prepare-usb.sh` | Writes USB; copies **all** offline content + docs |
| `scripts/04-update-usb.sh` | Incremental USB content update (mount only) |
| `scripts/lib/*` | Implementation helpers for the numbered steps |
| `scripts/airgap-setup-1-copy-mirror.sh` | Target step 1: USB → local mirror |
| `scripts/airgap-setup-2-install.sh` | Target step 2: packages from local disk |
| `scripts/lib/fetch-binary-tools.sh` | Build host: download + sha256-verify `binary-tools.txt` assets |
| `scripts/install-binary-tools.sh` | Target: install binaries/Helm plugins, fapolicyd trust, version checks |
