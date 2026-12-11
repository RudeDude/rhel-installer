#!/usr/bin/env bash
# Show local offline mirror layout and dnf repo pointers.
#
#   sudo offline-repo-status.sh
set -euo pipefail

LOCAL="${LOCAL_REPO_ROOT:-/var/lib/offline-repos}"
REPO_LOCAL=/etc/yum.repos.d/offline-local.repo
REPO_USB=/etc/yum.repos.d/offline-usb.repo

echo "Local offline mirror: $LOCAL"
if [[ -d "$LOCAL" ]]; then
  du -sh "$LOCAL" 2>/dev/null || true
  for d in BaseOS AppStream CodeReadyBuilder EPEL RPMFusion RKE2 python-wheels packages docs scripts ks; do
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
_LIST=""
for _cand in /usr/local/share/airgap/scripts/target-scripts.list "$LOCAL/scripts/target-scripts.list"; do
  if [[ -f "$_cand" ]]; then
    _LIST="$_cand"
    break
  fi
done
if [[ -n "$_LIST" ]]; then
  mapfile -t _HELPERS < <(sed -e 's/#.*$//' -e '/^[[:space:]]*$/d' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "$_LIST")
else
  _HELPERS=(airgap-common.sh authorize-offline-usb.sh mount-offline-usb.sh
            enable-offline-repos.sh offline-repo-status.sh configure-grub-timeout.sh
            install-airgap-helpers.sh airgap-setup-1-copy-mirror.sh
            airgap-setup-2-install.sh update-target-repo-from-usb.sh)
fi
for s in "${_HELPERS[@]}"; do
  if [[ -e "/usr/local/sbin/$s" ]]; then
    echo "  OK  $s"
  else
    echo "  --  $s"
  fi
done

echo
echo "Docs:"
for p in /root/README.md /root/airgap-docs; do
  if [[ -e "$p" ]]; then
    echo "  OK  $p"
  else
    echo "  --  $p"
  fi
done
