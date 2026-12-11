#!/usr/bin/env bash
# Build out/ks.cfg from template + package lists + config.env
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

if [[ -f "$ROOT/config.env" ]]; then
  # shellcheck disable=SC1091
  set +u
  source "$ROOT/config.env"
  set -u
else
  echo "Missing config.env — copy config.env.example first." >&2
  exit 1
fi

OUT_DIR="$ROOT/out"
KS_OUT="$OUT_DIR/ks.cfg"
TEMPLATE="$ROOT/kickstart/ks.cfg.template"
mkdir -p "$OUT_DIR"

: "${KS_HOSTNAME:=rhel8-airgap}"
: "${KS_TIMEZONE:=UTC}"
: "${KS_DISK:=sda}"
: "${KS_USER_NAME:=admin}"
: "${KS_USER_GECOS:=Local Admin}"
: "${KS_CLEARPART_ALL:=no}"
: "${KS_NETWORK_MODE:=dhcp}"
: "${KS_ENABLE_FIPS:=yes}"
: "${INCLUDE_RECOMMENDED:=yes}"
: "${USB_REPO_LABEL:=RHEL8OFFLINE}"
: "${KS_INSTALL_MODE:=liveimg}"
: "${KS_WANT_GUI:=yes}"
if [[ "${KS_WANT_GUI,,}" == "yes" || "$KS_WANT_GUI" == "1" ]]; then
  : "${KS_ENV_GROUP:=graphical-server-environment}"
else
  : "${KS_ENV_GROUP:=server-product-environment}"
fi
# STIG images often use GRUB_TIMEOUT=-1 (wait forever); default to 5s auto-boot
: "${KS_GRUB_TIMEOUT:=5}"

if [[ -z "${KS_ROOT_PASSWORD_HASH:-}" || "$KS_ROOT_PASSWORD_HASH" == *REPLACE* ]]; then
  echo "ERROR: Set KS_ROOT_PASSWORD_HASH in config.env" >&2
  echo "  openssl passwd -6 'YourRootPassword'" >&2
  exit 1
fi
if [[ -z "${KS_USER_PASSWORD_HASH:-}" || "$KS_USER_PASSWORD_HASH" == *REPLACE* ]]; then
  echo "ERROR: Set KS_USER_PASSWORD_HASH in config.env" >&2
  exit 1
fi

if [[ "$KS_NETWORK_MODE" == "static" ]]; then
  : "${KS_IP:?Need KS_IP for static}"
  : "${KS_NETMASK:?Need KS_NETMASK for static}"
  : "${KS_GATEWAY:?Need KS_GATEWAY for static}"
  : "${KS_NAMESERVER:=$KS_GATEWAY}"
  KS_NETWORK_LINE="network --bootproto=static --ip=${KS_IP} --netmask=${KS_NETMASK} --gateway=${KS_GATEWAY} --nameserver=${KS_NAMESERVER} --device=link --activate"
else
  KS_NETWORK_LINE="network --bootproto=dhcp --device=link --activate --onboot=on"
fi

# Storage / bootloader
if [[ "$KS_CLEARPART_ALL" == "yes" ]]; then
  KS_STORAGE_BLOCK="ignoredisk --only-use=${KS_DISK}
clearpart --all --initlabel --drives=${KS_DISK}
autopart --type=lvm"
  KS_BOOTLOADER_LINE="bootloader --location=mbr --boot-drive=${KS_DISK} --append=\"crashkernel=auto\""
else
  # Interactive partitioning — Anaconda will prompt for disks/layout.
  KS_STORAGE_BLOCK="# Interactive partitioning (no clearpart/autopart)
# Anaconda UI will ask for installation destination."
  KS_BOOTLOADER_LINE="bootloader --location=mbr --append=\"crashkernel=auto\""
fi

# Install source block
if [[ "$KS_INSTALL_MODE" == "liveimg" ]]; then
  KS_INSTALL_SOURCE_BLOCK="# Image Builder / liveimg media (fips-stig / nofips ISOs)
# Root filesystem comes from liveimg.tar.gz on the boot ISO.
liveimg --url=file:///run/install/repo/liveimg.tar.gz
# Extra RPMs + errata come from the USB offline partition in %post.
"
  KS_PACKAGES_BLOCK="%packages
# liveimg supplies the base OS image; keep %packages minimal/empty.
%end
"
else
  KS_INSTALL_SOURCE_BLOCK="# Traditional package install from offline USB tree
harddrive --partition=/dev/disk/by-label/${USB_REPO_LABEL} --dir=/
repo --name=\"AppStream\" --baseurl=file:///run/install/repo/AppStream
"
  EXTRA_GROUPS=""
  if [[ -f "$ROOT/packages/groups.txt" ]]; then
    while IFS= read -r grp; do
      [[ -n "$grp" ]] || continue
      # Environment group is already emitted via @^${KS_ENV_GROUP}
      [[ "$grp" == "$KS_ENV_GROUP" || "$grp" == "@^$KS_ENV_GROUP" ]] && continue
      if [[ "$grp" != @* ]]; then
        grp="@${grp}"
      fi
      EXTRA_GROUPS+="${grp}"$'\n'
    done < <(read_pkg_list "$ROOT/packages/groups.txt")
  fi
  KS_PACKAGES_BLOCK="%packages
@^${KS_ENV_GROUP}
${EXTRA_GROUPS}__PACKAGE_PLACEHOLDER__
dnf-plugins-core
%end
"
fi

PKG_LINES="$(read_pkg_list "$ROOT/packages/required.txt")"
if [[ "${INCLUDE_RECOMMENDED,,}" == "yes" || "$INCLUDE_RECOMMENDED" == "1" ]]; then
  PKG_LINES+=$'\n'"$(read_pkg_list "$ROOT/packages/recommended.txt")"
fi

# Unique package list (space-separated for dnf in %post; newline for %packages)
mapfile -t PKG_ARR < <(echo "$PKG_LINES" | sed '/^$/d' | sort -u)
POST_PKG_LIST="${PKG_ARR[*]}"
PKG_NL="$(printf '%s\n' "${PKG_ARR[@]}")"

# Single Python pass to render template + embed core helpers/README (available pre-USB)
export ROOT KS_OUT TEMPLATE \
  KS_INSTALL_MODE USB_REPO_LABEL KS_TIMEZONE KS_HOSTNAME \
  KS_ROOT_PASSWORD_HASH KS_USER_NAME KS_USER_PASSWORD_HASH KS_USER_GECOS \
  KS_NETWORK_LINE KS_STORAGE_BLOCK KS_BOOTLOADER_LINE \
  KS_INSTALL_SOURCE_BLOCK KS_PACKAGES_BLOCK \
  KS_ENABLE_FIPS KS_WANT_GUI KS_GRUB_TIMEOUT POST_PKG_LIST PKG_NL

python3 - <<'PY'
import os
from pathlib import Path

root = Path(os.environ["ROOT"])
text = Path(os.environ["TEMPLATE"]).read_text(encoding="utf-8")

scalars = [
    ("__KS_INSTALL_MODE__", os.environ["KS_INSTALL_MODE"]),
    ("__USB_REPO_LABEL__", os.environ["USB_REPO_LABEL"]),
    ("__KS_TIMEZONE__", os.environ["KS_TIMEZONE"]),
    ("__KS_HOSTNAME__", os.environ["KS_HOSTNAME"]),
    ("__KS_ROOT_PASSWORD_HASH__", os.environ["KS_ROOT_PASSWORD_HASH"]),
    ("__KS_USER_NAME__", os.environ["KS_USER_NAME"]),
    ("__KS_USER_PASSWORD_HASH__", os.environ["KS_USER_PASSWORD_HASH"]),
    ("__KS_USER_GECOS__", os.environ["KS_USER_GECOS"]),
    ("__KS_NETWORK_LINE__", os.environ["KS_NETWORK_LINE"]),
    ("__KS_STORAGE_BLOCK__", os.environ["KS_STORAGE_BLOCK"]),
    ("__KS_BOOTLOADER_LINE__", os.environ["KS_BOOTLOADER_LINE"]),
    ("__KS_INSTALL_SOURCE_BLOCK__", os.environ["KS_INSTALL_SOURCE_BLOCK"]),
    ("__KS_PACKAGES_BLOCK__", os.environ["KS_PACKAGES_BLOCK"]),
    ("__KS_ENABLE_FIPS__", os.environ["KS_ENABLE_FIPS"]),
    ("__KS_WANT_GUI__", os.environ["KS_WANT_GUI"]),
    ("__KS_GRUB_TIMEOUT__", os.environ["KS_GRUB_TIMEOUT"]),
    ("__KS_POST_PACKAGE_LIST__", os.environ["POST_PKG_LIST"]),
    ("__PACKAGE_PLACEHOLDER__", os.environ["PKG_NL"]),
]
for key, val in scalars:
    text = text.replace(key, val)

embeds = [
    ("__EMBED_AIRGAP_COMMON_SCRIPT__", root / "scripts/airgap-common.sh",
     "#!/bin/bash\necho 'airgap-common.sh missing at image build time' >&2"),
    ("__EMBED_AUTHORIZE_SCRIPT__", root / "scripts/authorize-offline-usb.sh",
     "#!/bin/bash\necho 'authorize-offline-usb.sh missing at image build time' >&2"),
    ("__EMBED_MOUNT_SCRIPT__", root / "scripts/mount-offline-usb.sh",
     "#!/bin/bash\necho 'mount-offline-usb.sh missing at image build time' >&2"),
    ("__EMBED_ENABLE_SCRIPT__", root / "scripts/enable-offline-repos.sh",
     "#!/bin/bash\necho 'enable-offline-repos.sh missing at image build time' >&2"),
    ("__EMBED_STATUS_SCRIPT__", root / "scripts/offline-repo-status.sh",
     "#!/bin/bash\necho 'offline-repo-status.sh missing at image build time' >&2"),
    ("__EMBED_GRUB_TIMEOUT_SCRIPT__", root / "scripts/configure-grub-timeout.sh",
     "#!/bin/bash\necho 'configure-grub-timeout.sh missing at image build time' >&2"),
    ("__EMBED_ROOT_README__", root / "docs/ROOT-HOME-README.md",
     "# See docs/OFFLINE-INSTALL.md on the USB media"),
]
for key, path, stub in embeds:
    val = path.read_text(encoding="utf-8").rstrip("\n") if path.is_file() else stub
    text = text.replace(key, val)

out_path = Path(os.environ["KS_OUT"])
out_path.write_text(text, encoding="utf-8")
PY

# Stage ALL target-facing scripts + docs into offline-repo early (for USB + install)
REPO_OUT="${REPO_DIR:-$ROOT/out/offline-repo}"
if [[ "$REPO_OUT" != /* ]]; then REPO_OUT="$ROOT/${REPO_OUT#./}"; fi
mkdir -p "$REPO_OUT/ks" "$REPO_OUT/scripts" "$REPO_OUT/docs" "$REPO_OUT/packages"
cp -a "$KS_OUT" "$REPO_OUT/ks/ks.cfg"

# Target script list (single source of truth); prune stale scripts before copying
rm -f "$REPO_OUT/scripts"/*.sh "$REPO_OUT/scripts/target-scripts.list"
if [[ -f "$ROOT/scripts/target-scripts.list" ]]; then
  cp -a "$ROOT/scripts/target-scripts.list" "$REPO_OUT/scripts/"
  mapfile -t TARGET_SCRIPTS < <(read_pkg_list "$ROOT/scripts/target-scripts.list")
else
  TARGET_SCRIPTS=(
    airgap-common.sh
    authorize-offline-usb.sh mount-offline-usb.sh enable-offline-repos.sh
    offline-repo-status.sh configure-grub-timeout.sh install-airgap-helpers.sh
    airgap-setup-1-copy-mirror.sh airgap-setup-2-install.sh
    update-target-repo-from-usb.sh
  )
fi
for s in "${TARGET_SCRIPTS[@]}"; do
  if [[ -f "$ROOT/scripts/$s" ]]; then
    cp -a "$ROOT/scripts/$s" "$REPO_OUT/scripts/"
    chmod 755 "$REPO_OUT/scripts/$s"
  else
    echo "WARN: target script missing: $s" >&2
  fi
done

# Keep default-install manifest in sync with packages/*.txt
bash "$ROOT/scripts/lib/generate-installed-manifest.sh" "$ROOT/docs/INSTALLED-SOFTWARE-MANIFEST.md" || true

rm -f "$REPO_OUT/docs"/*.md
cp -a "$ROOT/docs"/*.md "$REPO_OUT/docs/" 2>/dev/null || true
cp -a "$ROOT/docs/OFFLINE-INSTALL.md" "$REPO_OUT/OFFLINE-INSTALL.md" 2>/dev/null || true
rm -f "$REPO_OUT/packages"/*.txt
cp -a "$ROOT/packages"/*.txt "$REPO_OUT/packages/" 2>/dev/null || true
[[ -f "$ROOT/README.md" ]] && cp -a "$ROOT/README.md" "$REPO_OUT/docs/PROJECT-README.md"

# Sanity: no leftover embed placeholders
if grep -q '__EMBED_' "$KS_OUT"; then
  echo "ERROR: unresolved embed placeholders remain in $KS_OUT:" >&2
  grep -n '__EMBED_' "$KS_OUT" >&2 || true
  exit 1
fi

echo "Wrote $KS_OUT"
echo "  Install mode: $KS_INSTALL_MODE"
echo "  Partitioning: $([[ "$KS_CLEARPART_ALL" == "yes" ]] && echo automated || echo interactive)"
echo "  FIPS: $KS_ENABLE_FIPS  GUI:%post=$KS_WANT_GUI"
echo "  Post packages: ${#PKG_ARR[@]}"
echo "  Staged ${#TARGET_SCRIPTS[@]} helpers + docs into $REPO_OUT/{scripts,docs,packages}"
echo "Done generating ks.cfg"
