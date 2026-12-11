#!/usr/bin/env bash
# Shared helpers for the BUILD-HOST scripts only (01-04 and scripts/lib/*).
#
# Do NOT source this from target-facing helpers: those scripts are embedded
# verbatim into ks.cfg and/or copied standalone to /usr/local/sbin and the USB,
# so they must stay self-contained. Build-host scripts already source
# lib/ensure-container.sh, so sharing code here is safe.
#
# Usage:
#   source "$(dirname "${BASH_SOURCE[0]}")/common.sh"   # from a lib/ script
#   load_config_env "$ROOT"                             # or "$ROOT" 1 if required
#   mapfile -t PKGS < <(read_pkg_list "$PKG_FILE")

# read_pkg_list <file>
#   Emit one package/requirement per line from a list file: strip "#" comments,
#   trim surrounding whitespace, and drop blank lines. Missing file -> no output.
read_pkg_list() {
  local f="${1:-}"
  [[ -n "$f" && -f "$f" ]] || return 0
  sed -e 's/#.*$//' -e '/^[[:space:]]*$/d' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "$f"
}

# load_config_env <root> [required=0]
#   Sources <root>/config.env safely with set +u, normalizes REPO_DIR, and
#   defaults CONTAINER_NAME. Exits 1 if required=1 and config.env is missing.
load_config_env() {
  local root="$1" required="${2:-0}"
  if [[ -f "$root/config.env" ]]; then
    set +u
    # shellcheck disable=SC1091
    source "$root/config.env"
    set -u
  elif [[ "$required" -eq 1 ]]; then
    echo "Missing config.env — copy config.env.example first." >&2
    exit 1
  fi
  REPO_DIR="${REPO_DIR:-$root/out/offline-repo}"
  [[ "$REPO_DIR" != /* ]] && REPO_DIR="$root/${REPO_DIR#./}"
  CONTAINER_NAME="${CONTAINER_NAME:-rhel8-reposync}"
}

# read_target_scripts <root>
#   Emit target script basenames from scripts/target-scripts.list (single source
#   of truth, with built-in fallback if the list file is absent).
read_target_scripts() {
  local root="$1"
  local list="$root/scripts/target-scripts.list"
  if [[ -f "$list" ]]; then
    read_pkg_list "$list"
  else
    printf '%s\n' \
      airgap-common.sh \
      authorize-offline-usb.sh \
      mount-offline-usb.sh \
      enable-offline-repos.sh \
      offline-repo-status.sh \
      configure-grub-timeout.sh \
      install-airgap-helpers.sh \
      airgap-setup-1-copy-mirror.sh \
      airgap-setup-2-install.sh \
      update-target-repo-from-usb.sh
  fi
}

# stage_operator_files <root> <dest>
#   Stage ks/ks.cfg, target scripts (pruning stale scripts), packages/*.txt,
#   and docs/*.md into <dest>.
stage_operator_files() {
  local root="$1" dest="$2"
  mkdir -p "$dest/ks" "$dest/scripts" "$dest/docs" "$dest/packages"

  if [[ -f "$root/out/ks.cfg" ]]; then
    cp -a "$root/out/ks.cfg" "$dest/ks/ks.cfg"
  else
    echo "WARN: out/ks.cfg missing — run ./scripts/02-build-kickstart-iso.sh" >&2
  fi

  rm -f "$dest/scripts"/*.sh "$dest/scripts/target-scripts.list"
  [[ -f "$root/scripts/target-scripts.list" ]] && cp -a "$root/scripts/target-scripts.list" "$dest/scripts/"
  local -a scripts=()
  mapfile -t scripts < <(read_target_scripts "$root")
  local s
  for s in "${scripts[@]}"; do
    if [[ -f "$root/scripts/$s" ]]; then
      cp -a "$root/scripts/$s" "$dest/scripts/$s"
      chmod 755 "$dest/scripts/$s"
    else
      echo "WARN: target script missing: $s" >&2
    fi
  done

  rm -f "$dest/packages"/*.txt
  if [[ -d "$root/packages" ]]; then
    cp -a "$root/packages"/*.txt "$dest/packages/" 2>/dev/null || true
  fi

  rm -f "$dest/docs"/*.md
  if [[ -d "$root/docs" ]]; then
    cp -a "$root/docs"/*.md "$dest/docs/" 2>/dev/null || true
  fi
  [[ -f "$root/docs/OFFLINE-INSTALL.md" ]] && cp -a "$root/docs/OFFLINE-INSTALL.md" "$dest/OFFLINE-INSTALL.md"
  [[ -f "$root/README.md" ]] && cp -a "$root/README.md" "$dest/docs/PROJECT-README.md"
}

# write_readme_on_media <dest> <usb_label> <header_note>
#   Canonical README-ON-MEDIA.txt writer shared by USB prepare/update scripts.
write_readme_on_media() {
  local dest="$1" label="${2:-RHEL8OFFLINE}" note="${3:-RHEL 8.10 air-gapped media}"
  cat > "$dest/README-ON-MEDIA.txt" <<EOF
${note}
Updated: $(date -Is)
Repo filesystem label: ${label}

START HERE:
  docs/ROOT-HOME-README.md   (installed as /root/README.md on target)
  docs/OFFLINE-INSTALL.md    (also OFFLINE-INSTALL.md at partition root)

Layout:
  BaseOS/  AppStream/  CodeReadyBuilder/
  EPEL/                 # htop, nload, pv, keepassxc, rdesktop, ansible, …
  RPMFusion/            # ffmpeg, gstreamer codecs, vlc, exfat, …
  RKE2/                 # Rancher RKE2 RPMs (manual install: dnf install rke2-server)
  python-wheels/        # pipx, numpy, scapy, … (offline pip)
  packages/             # required.txt, epel-extra.txt, python-extra.txt, …
  docs/                 # ROOT-HOME-README, OFFLINE-INSTALL, ADDING-PACKAGES, …
  scripts/              # all target helpers (airgap-setup-*, authorize, update, …)
  ks/ks.cfg

Quick start on installed system (two steps):
  sudo authorize-offline-usb.sh
  sudo mount-offline-usb.sh
  sudo bash /mnt/rhel8offline/scripts/airgap-setup-1-copy-mirror.sh   # STEP 1 of 2
  sudo umount /mnt/rhel8offline
  # unplug USB, then:
  sudo airgap-setup-2-install.sh                                      # STEP 2 of 2

Day-to-day (no USB): see /root/README.md
  sudo offline-repo-status.sh
  sudo dnf install <package>
EOF
}
