#!/usr/bin/env bash
# ==== Air-gap first-time setup — STEP 2 of 2 ====  (RUN FROM LOCAL DISK; USB unplugged)
#
# Prerequisites: STEP 1 of 2 already done:
#   sudo bash /mnt/rhel8offline/scripts/airgap-setup-1-copy-mirror.sh
#   sudo umount /mnt/rhel8offline && unplug USB
#
#   sudo airgap-setup-2-install.sh
#   # or: sudo /usr/local/sbin/airgap-setup-2-install.sh
#   # or: sudo bash /var/lib/offline-repos/scripts/airgap-setup-2-install.sh
#
# Installs packages, EPEL extras, Python wheels, binary CLI tools, GUI from LOCAL_REPO_ROOT only.
#
# Env:
#   LOCAL_REPO_ROOT      default /var/lib/offline-repos
#   USB_MNT              default /mnt/rhel8offline
#   INCLUDE_RECOMMENDED  default yes  (set no to skip recommended.txt)
#   KS_WANT_GUI          default yes  (set no to skip Server with GUI)
#   GRUB_TIMEOUT         default 5
set -euo pipefail

LOCAL_REPO_ROOT="${LOCAL_REPO_ROOT:-/var/lib/offline-repos}"
USB_MNT="${USB_MNT:-/mnt/rhel8offline}"
INCLUDE_RECOMMENDED="${INCLUDE_RECOMMENDED:-yes}"
KS_WANT_GUI="${KS_WANT_GUI:-yes}"
REPO_FILE_LOCAL="/etc/yum.repos.d/offline-local.repo"

if [[ "$(id -u)" -ne 0 ]]; then
  echo "Run as root" >&2
  exit 1
fi

AIRGAP_SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=airgap-common.sh
if [[ -f "${AIRGAP_SELF_DIR}/airgap-common.sh" ]]; then
  # shellcheck disable=SC1091
  source "${AIRGAP_SELF_DIR}/airgap-common.sh"
elif [[ -f /usr/local/share/airgap/scripts/airgap-common.sh ]]; then
  # shellcheck disable=SC1091
  source /usr/local/share/airgap/scripts/airgap-common.sh
elif [[ -f "${LOCAL_REPO_ROOT}/scripts/airgap-common.sh" ]]; then
  # shellcheck disable=SC1091
  source "${LOCAL_REPO_ROOT}/scripts/airgap-common.sh"
else
  echo "ERROR: airgap-common.sh not found (run STEP 1 so helpers are installed)" >&2
  exit 1
fi

log() { airgap_log "$@"; }

# Refuse if this script is still executing from a USB mount path (common mistake)
script_src="${BASH_SOURCE[0]}"
if [[ -e "$script_src" ]]; then
  real="$(readlink -f "$script_src" 2>/dev/null || echo "$script_src")"
  if findmnt -n -T "$real" 2>/dev/null | grep -qiE "usb|removable|${USB_MNT}" \
     || [[ "$real" == "${USB_MNT}"/* ]]; then
    echo "ERROR: This script appears to be running from USB media ($real)." >&2
    echo "Copy step (STEP 1 of 2) must finish first; then run the local copy:" >&2
    echo "  sudo /usr/local/sbin/airgap-setup-2-install.sh" >&2
    echo "  sudo bash ${LOCAL_REPO_ROOT}/scripts/airgap-setup-2-install.sh" >&2
    exit 1
  fi
fi

echo
echo "############################################################"
echo "# STEP 2 of 2: install packages from local disk (offline)  #"
echo "############################################################"

if ! airgap_local_mirror_ok "$LOCAL_REPO_ROOT"; then
  echo "ERROR: local offline mirror missing or incomplete at $LOCAL_REPO_ROOT" >&2
  echo "Run STEP 1 of 2 first (USB inserted):" >&2
  echo "  sudo bash /mnt/rhel8offline/scripts/airgap-setup-1-copy-mirror.sh" >&2
  ls -la "$LOCAL_REPO_ROOT" 2>/dev/null || true
  exit 1
fi

export LOCAL_REPO_ROOT
if ! airgap_step_enable_repos; then
  exit 1
fi

if ! grep -q "file://${LOCAL_REPO_ROOT}/BaseOS" "$REPO_FILE_LOCAL" 2>/dev/null; then
  echo "ERROR: $REPO_FILE_LOCAL does not point at local BaseOS" >&2
  echo "Re-run airgap-setup-1-copy-mirror.sh with USB inserted." >&2
  exit 1
fi

# Ensure no repo still points at a USB mount
if grep -r "file://${USB_MNT}" /etc/yum.repos.d/*.repo 2>/dev/null; then
  echo "ERROR: a yum repo still points at ${USB_MNT} — fix repos before install" >&2
  exit 1
fi

# Resolve package lists staged with the offline media (not a hard-coded dnf line)
find_pkg_list() {
  local name="$1" d
  for d in \
    "$LOCAL_REPO_ROOT/packages" \
    /root/airgap-packages \
    /usr/local/share/airgap/packages
  do
    if [[ -f "$d/$name" ]]; then
      echo "$d/$name"
      return 0
    fi
  done
  return 1
}

# Read one-name-per-line package file (strip comments / blanks)
pkg_file_to_array() {
  local f="$1"
  [[ -f "$f" ]] || return 0
  sed -e 's/#.*$//' -e '/^[[:space:]]*$/d' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "$f"
}

dnf_install_list() {
  local label="$1"
  shift
  local -a pkgs=("$@")
  if [[ ${#pkgs[@]} -eq 0 ]]; then
    log "No packages for: $label (skip)"
    return 0
  fi
  log "Installing $label (${#pkgs[@]} packages) from local offline repos"
  dnf -y --disablerepo='*' --enablerepo='offline-local-*' install "${pkgs[@]}"
}

dnf clean all >/dev/null 2>&1 || true

log "Applying upgrades from LOCAL offline mirror"
dnf -y --disablerepo='*' --enablerepo='offline-local-*' upgrade || true

mapfile -t REQ_PKGS < <(pkg_file_to_array "$(find_pkg_list required.txt || true)")
REC_PKGS=()
if [[ "${INCLUDE_RECOMMENDED,,}" == "yes" || "$INCLUDE_RECOMMENDED" == "1" ]]; then
  mapfile -t REC_PKGS < <(pkg_file_to_array "$(find_pkg_list recommended.txt || true)")
else
  log "INCLUDE_RECOMMENDED=${INCLUDE_RECOMMENDED} — skipping recommended.txt"
fi
mapfile -t EPEL_PKGS < <(pkg_file_to_array "$(find_pkg_list epel-extra.txt || true)")
mapfile -t FUSION_PKGS < <(pkg_file_to_array "$(find_pkg_list rpmfusion-extra.txt || true)")
mapfile -t PY_PKGS < <(pkg_file_to_array "$(find_pkg_list python-extra.txt || true)")

if [[ ${#REQ_PKGS[@]} -eq 0 && ${#REC_PKGS[@]} -eq 0 ]]; then
  echo "ERROR: no required.txt / recommended.txt found under $LOCAL_REPO_ROOT/packages (or airgap copies)." >&2
  echo "Re-run airgap-setup-1-copy-mirror.sh so packages/*.txt are on the local mirror." >&2
  exit 1
fi

# Combined install (BaseOS/AppStream/CRB + EPEL + RPM Fusion offline trees)
[[ ${#REQ_PKGS[@]} -gt 0 ]] && dnf_install_list "required.txt" "${REQ_PKGS[@]}"
[[ ${#REC_PKGS[@]} -gt 0 ]] && dnf_install_list "recommended.txt" "${REC_PKGS[@]}"

systemctl enable --now sshd 2>/dev/null || systemctl enable sshd 2>/dev/null || true

if [[ ${#EPEL_PKGS[@]} -gt 0 ]]; then
  if [[ -d "$LOCAL_REPO_ROOT/EPEL/repodata" || -d "$LOCAL_REPO_ROOT/EPEL/Packages" ]]; then
    dnf_install_list "epel-extra.txt" "${EPEL_PKGS[@]}"
  else
    echo "ERROR: EPEL packages listed but EPEL tree missing under $LOCAL_REPO_ROOT/EPEL" >&2
    echo "On build host: edit packages/epel-extra.txt && ./scripts/01-fetch-offline-content.sh" >&2
    exit 1
  fi
fi

if [[ ${#FUSION_PKGS[@]} -gt 0 ]]; then
  if [[ -d "$LOCAL_REPO_ROOT/RPMFusion/repodata" || -d "$LOCAL_REPO_ROOT/RPMFusion/Packages" ]]; then
    dnf_install_list "rpmfusion-extra.txt" "${FUSION_PKGS[@]}"
  else
    echo "ERROR: RPM Fusion packages listed but RPMFusion/ tree missing under $LOCAL_REPO_ROOT" >&2
    echo "On build host: edit packages/rpmfusion-extra.txt && ./scripts/01-fetch-offline-content.sh" >&2
    exit 1
  fi
fi

WHEEL_DIR="${LOCAL_REPO_ROOT}/python-wheels"
if [[ ${#PY_PKGS[@]} -gt 0 || -f "$WHEEL_DIR/requirements.txt" ]]; then
  log "Installing Python wheels offline from $WHEEL_DIR"
  if [[ -d "$WHEEL_DIR" ]] && compgen -G "$WHEEL_DIR/*.whl" >/dev/null; then
    REQ="$WHEEL_DIR/requirements.txt"
    if [[ -f "$REQ" ]]; then
      python3.11 -m pip install --no-index --find-links="$WHEEL_DIR" -r "$REQ"
    else
      python3.11 -m pip install --no-index --find-links="$WHEEL_DIR" "$WHEEL_DIR"/*.whl
    fi
    python3.11 -m pipx ensurepath 2>/dev/null || true
  else
    echo "ERROR: Python wheels not found at $WHEEL_DIR" >&2
    exit 1
  fi
else
  log "No Python packages listed in python-extra.txt — skipping wheel install"
fi

BINTOOLS_DIR="${LOCAL_REPO_ROOT}/binary-tools"
mapfile -t BINTOOLS < <(pkg_file_to_array "$(find_pkg_list binary-tools.txt || true)")
if [[ -f "$BINTOOLS_DIR/binary-tools.txt" ]]; then
  log "Installing third-party CLI tools (kubectl, helm, helm-diff, …) from $BINTOOLS_DIR"
  if [[ -x /usr/local/sbin/install-binary-tools.sh ]]; then
    /usr/local/sbin/install-binary-tools.sh "$BINTOOLS_DIR"
  else
    bash "$LOCAL_REPO_ROOT/scripts/install-binary-tools.sh" "$BINTOOLS_DIR"
  fi
elif [[ ${#BINTOOLS[@]} -gt 0 ]]; then
  echo "ERROR: binary tools listed but $BINTOOLS_DIR is missing" >&2
  echo "On build host: ./scripts/01-fetch-offline-content.sh (stages out/offline-repo/binary-tools)" >&2
  exit 1
fi

if [[ "${KS_WANT_GUI,,}" == "yes" || "$KS_WANT_GUI" == "1" ]]; then
  log "Installing Server with GUI (if needed)"
  dnf -y --disablerepo='*' --enablerepo='offline-local-*' groupinstall "Server with GUI" || \
    dnf -y --disablerepo='*' --enablerepo='offline-local-*' install @graphical-server-environment
  systemctl set-default graphical.target || true
else
  log "KS_WANT_GUI=${KS_WANT_GUI} — skipping Server with GUI"
fi

log "Refreshing helpers/docs from local mirror"
airgap_install_helpers_from "$LOCAL_REPO_ROOT"

log "Configuring GRUB menu auto-timeout (STIG often disables this)"
if [[ -x /usr/local/sbin/configure-grub-timeout.sh ]]; then
  GRUB_TIMEOUT="${GRUB_TIMEOUT:-5}" /usr/local/sbin/configure-grub-timeout.sh "${GRUB_TIMEOUT:-5}" || true
elif [[ -x "$LOCAL_REPO_ROOT/scripts/configure-grub-timeout.sh" ]]; then
  bash "$LOCAL_REPO_ROOT/scripts/configure-grub-timeout.sh" "${GRUB_TIMEOUT:-5}" || true
fi

log "STEP 2 of 2 (airgap-setup-2-install) complete."
echo "  Local mirror:  $LOCAL_REPO_ROOT  ($(du -sh "$LOCAL_REPO_ROOT" | awk '{print $1}'))"
echo "  dnf repos:     $REPO_FILE_LOCAL"
echo "  Root guide:    /root/README.md"
echo "  Status:        sudo offline-repo-status.sh"
echo "  Reboot if the GUI or kernel was updated."
rpm -qa | wc -l | xargs -I{} echo "  Installed RPMs: {}"
systemctl is-active sshd 2>/dev/null | xargs -I{} echo "  sshd: {}" || true
python3.11 -m pip show pipx 2>/dev/null | head -2 || true
