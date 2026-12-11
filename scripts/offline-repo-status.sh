#!/usr/bin/env bash
# Show local offline mirror layout and dnf repo pointers.
#
#   sudo offline-repo-status.sh
set -euo pipefail

# airgap-common.sh supplies the helper list. Without it, the rest of the
# status still prints; only the helper section is skipped.
AIRGAP_SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_HAVE_COMMON=1
# shellcheck source=airgap-common.sh
if [[ -f "${AIRGAP_SELF_DIR}/airgap-common.sh" ]]; then
  # shellcheck disable=SC1091
  source "${AIRGAP_SELF_DIR}/airgap-common.sh"
elif [[ -f /usr/local/share/airgap/scripts/airgap-common.sh ]]; then
  # shellcheck disable=SC1091
  source /usr/local/share/airgap/scripts/airgap-common.sh
else
  _HAVE_COMMON=0
fi

LOCAL="${LOCAL_REPO_ROOT:-/var/lib/offline-repos}"
REPO_LOCAL=/etc/yum.repos.d/offline-local.repo
REPO_USB=/etc/yum.repos.d/offline-usb.repo

echo "Local offline mirror: $LOCAL"
if [[ -d "$LOCAL" ]]; then
  du -sh "$LOCAL" 2>/dev/null || true
  for d in BaseOS AppStream CodeReadyBuilder EPEL RPMFusion RKE2 python-wheels binary-tools packages docs scripts ks; do
    if [[ -e "$LOCAL/$d" ]]; then
      printf '  %-18s %s\n' "$d" "$(du -sh "$LOCAL/$d" 2>/dev/null | awk '{print $1}')"
    else
      printf '  %-18s MISSING\n' "$d"
    fi
  done
else
  echo "  (directory missing — run airgap-setup-1-copy-mirror.sh with USB inserted)"
fi

echo
echo "Repo files:"
for rf in "$REPO_LOCAL" "$REPO_USB"; do
  if [[ -f "$rf" ]]; then
    echo "  $rf"
    grep -E '^\[[^]]+\]|^baseurl=|^enabled=' "$rf" 2>/dev/null | sed 's/^/    /' || true
  else
    echo "  $rf (absent)"
  fi
done

echo
echo "Helpers on PATH (/usr/local/sbin):"
if [[ "$_HAVE_COMMON" -eq 1 ]]; then
  mapfile -t _HELPERS < <(airgap_read_target_scripts)
  for s in "${_HELPERS[@]}"; do
    if [[ -e "/usr/local/sbin/$s" ]]; then
      echo "  OK  $s"
    else
      echo "  --  $s"
    fi
  done
else
  echo "  (airgap-common.sh not found — cannot read the helper list)"
fi

echo
echo "Docs:"
for p in /root/README.md /root/airgap-docs; do
  if [[ -e "$p" ]]; then
    echo "  OK  $p"
  else
    echo "  --  $p"
  fi
done
