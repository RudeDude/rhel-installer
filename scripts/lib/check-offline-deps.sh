#!/usr/bin/env bash
# Verify that packages from packages/*.txt can be resolved using ONLY
# the offline trees under out/offline-repo (no CDN).
#
# Uses the registered rhel8-reposync container with file:// repos.
# Keep lists in packages/{required,recommended,epel-extra}.txt — same as
# airgap-setup-2-install.sh / lib/generate-kickstart.sh.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

if [[ -f "$ROOT/config.env" ]]; then
  set +u
  # shellcheck disable=SC1091
  source "$ROOT/config.env"
  set -u
fi

REPO_DIR="${REPO_DIR:-$ROOT/out/offline-repo}"
if [[ "$REPO_DIR" != /* ]]; then REPO_DIR="$ROOT/${REPO_DIR#./}"; fi
CONTAINER_NAME="${CONTAINER_NAME:-rhel8-reposync}"
INCLUDE_RECOMMENDED="${INCLUDE_RECOMMENDED:-yes}"
CHECK_GUI_GROUP="${CHECK_GUI_GROUP:-0}"

mapfile -t RHEL_PKGS < <({
  read_pkg_list "$ROOT/packages/required.txt"
  if [[ "${INCLUDE_RECOMMENDED,,}" == "yes" || "$INCLUDE_RECOMMENDED" == "1" ]]; then
    read_pkg_list "$ROOT/packages/recommended.txt"
  fi
} | sort -u)

mapfile -t EPEL_PKGS < <(read_pkg_list "$ROOT/packages/epel-extra.txt" | sort -u)
mapfile -t FUSION_PKGS < <(read_pkg_list "$ROOT/packages/rpmfusion-extra.txt" | sort -u)
# Manual-only RHEL packages (must resolve offline; not auto-installed on target)
mapfile -t MANUAL_PKGS < <(read_pkg_list "$ROOT/packages/available-manual.txt" | sort -u)

if ! docker ps --format '{{.Names}}' | grep -qx "$CONTAINER_NAME"; then
  if [[ "${AIRGAP_CONTAINER_READY:-0}" != "1" ]]; then
    # shellcheck disable=SC1091
    source "$(dirname "${BASH_SOURCE[0]}")/ensure-container.sh"
  else
    echo "Container $CONTAINER_NAME not running. Start with ./scripts/01-fetch-offline-content.sh first." >&2
    exit 1
  fi
fi

for d in BaseOS AppStream; do
  if [[ ! -d "$REPO_DIR/$d/repodata" ]]; then
    echo "Missing $REPO_DIR/$d/repodata — run reposync first." >&2
    exit 1
  fi
done

HAVE_CRB=0
[[ -d "$REPO_DIR/CodeReadyBuilder/repodata" || -d "$REPO_DIR/CodeReadyBuilder/Packages" ]] && HAVE_CRB=1
HAVE_EPEL=0
if [[ -d "$REPO_DIR/EPEL/repodata" ]]; then
  HAVE_EPEL=1
else
  echo "WARN: no EPEL/repodata — EPEL package checks will fail or be skipped."
  echo "      Run: ./scripts/01-fetch-offline-content.sh"
fi
HAVE_FUSION=0
if [[ -d "$REPO_DIR/RPMFusion/repodata" ]]; then
  HAVE_FUSION=1
else
  echo "WARN: no RPMFusion/repodata — Fusion package checks will be skipped."
  echo "      Run: ./scripts/01-fetch-offline-content.sh"
fi
HAVE_RKE2=0
mapfile -t RKE2_PKGS < <(read_pkg_list "$ROOT/packages/rke2-extra.txt" | sort -u)
if [[ -d "$REPO_DIR/RKE2/repodata" ]]; then
  HAVE_RKE2=1
else
  echo "WARN: no RKE2/repodata — RKE2 package checks will be skipped."
fi

echo "==> Checking deps offline using only file:// repos under /repo"
echo "    RHEL packages (required+recommended): ${#RHEL_PKGS[@]}"
echo "    EPEL packages (epel-extra.txt): ${#EPEL_PKGS[@]} (have_epel=$HAVE_EPEL have_crb=$HAVE_CRB)"
echo "    RPM Fusion packages (rpmfusion-extra.txt): ${#FUSION_PKGS[@]} (have_fusion=$HAVE_FUSION)"
echo "    Manual-only RHEL (available-manual.txt): ${#MANUAL_PKGS[@]}"
echo "    RKE2 packages (rke2-extra.txt): ${#RKE2_PKGS[@]} (have_rke2=$HAVE_RKE2)"
echo

# Pass package lists via temporary dir on bind-mounted /repo; always remove on exit
CHECK_DIR="$REPO_DIR/.check"
cleanup_check() { rm -rf "$CHECK_DIR"; }
trap cleanup_check EXIT
mkdir -p "$CHECK_DIR"
printf '%s\n' "${RHEL_PKGS[@]}" > "$CHECK_DIR/rhel-pkgs.txt"
printf '%s\n' "${EPEL_PKGS[@]}" > "$CHECK_DIR/epel-pkgs.txt"
printf '%s\n' "${FUSION_PKGS[@]}" > "$CHECK_DIR/fusion-pkgs.txt"
printf '%s\n' "${MANUAL_PKGS[@]}" > "$CHECK_DIR/manual-pkgs.txt"
printf '%s\n' "${RKE2_PKGS[@]}" > "$CHECK_DIR/rke2-pkgs.txt"

docker exec -u 0 -e HAVE_EPEL="$HAVE_EPEL" -e HAVE_CRB="$HAVE_CRB" -e HAVE_FUSION="$HAVE_FUSION" \
  -e HAVE_RKE2="$HAVE_RKE2" -e CHECK_GUI_GROUP="$CHECK_GUI_GROUP" \
  "$CONTAINER_NAME" bash -lc '
set -euo pipefail
mkdir -p /etc/yum.repos.d/offline-check.d
CRB_EN=0
[[ "${HAVE_CRB:-0}" == "1" ]] && CRB_EN=1
EPEL_EN=0
[[ "${HAVE_EPEL:-0}" == "1" ]] && EPEL_EN=1
FUSION_EN=0
[[ "${HAVE_FUSION:-0}" == "1" ]] && FUSION_EN=1
RKE2_EN=0
[[ "${HAVE_RKE2:-0}" == "1" ]] && RKE2_EN=1

cat > /etc/yum.repos.d/offline-check.d/local.repo <<EOF
[local-baseos]
name=local BaseOS
baseurl=file:///repo/BaseOS
enabled=1
gpgcheck=0
module_hotfixes=1

[local-appstream]
name=local AppStream
baseurl=file:///repo/AppStream
enabled=1
gpgcheck=0
module_hotfixes=1

[local-crb]
name=local CRB
baseurl=file:///repo/CodeReadyBuilder
enabled=${CRB_EN}
gpgcheck=0
module_hotfixes=1

[local-epel]
name=local EPEL
baseurl=file:///repo/EPEL
enabled=${EPEL_EN}
gpgcheck=0

[local-rpmfusion]
name=local RPM Fusion
baseurl=file:///repo/RPMFusion
enabled=${FUSION_EN}
gpgcheck=0

[local-rke2]
name=local RKE2
baseurl=file:///repo/RKE2
enabled=${RKE2_EN}
gpgcheck=0
EOF

dnf -q --setopt=reposdir=/etc/yum.repos.d/offline-check.d clean all || true

mapfile -t RHEL_PKGS < <(sed "/^$/d" /repo/.check/rhel-pkgs.txt 2>/dev/null || true)
mapfile -t EPEL_PKGS < <(sed "/^$/d" /repo/.check/epel-pkgs.txt 2>/dev/null || true)
mapfile -t FUSION_PKGS < <(sed "/^$/d" /repo/.check/fusion-pkgs.txt 2>/dev/null || true)
mapfile -t MANUAL_PKGS < <(sed "/^$/d" /repo/.check/manual-pkgs.txt 2>/dev/null || true)
mapfile -t RKE2_PKGS < <(sed "/^$/d" /repo/.check/rke2-pkgs.txt 2>/dev/null || true)

EN_REPOS="local-baseos,local-appstream"
[[ "$CRB_EN" -eq 1 ]] && EN_REPOS+=",local-crb"
[[ "$EPEL_EN" -eq 1 ]] && EN_REPOS+=",local-epel"
[[ "$FUSION_EN" -eq 1 ]] && EN_REPOS+=",local-rpmfusion"
[[ "$RKE2_EN" -eq 1 ]] && EN_REPOS+=",local-rke2"

GUI_REPOS="local-baseos,local-appstream"
[[ "$CRB_EN" -eq 1 ]] && GUI_REPOS+=",local-crb"

check_set() {
  local label="$1"; shift
  echo "---- $label ----"
  if [[ "$#" -eq 0 ]]; then
    echo "(empty set)"
    return 0
  fi
  local dl st n
  dl=$(mktemp -d /tmp/offline-dl.XXXXXX)
  set +e
  dnf --setopt=reposdir=/etc/yum.repos.d/offline-check.d \
      --disablerepo="*" \
      --enablerepo="$EN_REPOS" \
      install --downloadonly -y --downloaddir="$dl" "$@" 2>&1
  st=$?
  set -e
  n=$(find "$dl" -name "*.rpm" 2>/dev/null | wc -l)
  rm -rf "$dl"
  if [[ $st -eq 0 ]]; then
    echo "OK: $label resolves offline (would download $n rpms)"
    return 0
  fi
  echo "FAIL: $label could not resolve offline (dnf exit $st)" >&2
  echo "      If incorrect checksum / missing RPM under BaseOS/AppStream:" >&2
  echo "        CDN metadata listed RPMs that newest-only reposync never downloaded." >&2
  echo "        Fix:  ./scripts/lib/rebuild-offline-repodata.sh" >&2
  echo "        (or re-run ./scripts/01-fetch-offline-content.sh)" >&2
  echo "      Else: re-run ./scripts/01-fetch-offline-content.sh (needs network + subscription)." >&2
  return 1
}

rc=0
check_set "RHEL package list (required+recommended)" "${RHEL_PKGS[@]}" || rc=1
if [[ "${HAVE_EPEL}" == "1" && ${#EPEL_PKGS[@]} -gt 0 ]]; then
  check_set "EPEL package list (epel-extra.txt)" "${EPEL_PKGS[@]}" || rc=1
fi
if [[ "${HAVE_FUSION}" == "1" && ${#FUSION_PKGS[@]} -gt 0 ]]; then
  check_set "RPM Fusion package list (rpmfusion-extra.txt)" "${FUSION_PKGS[@]}" || rc=1
fi
if [[ ${#MANUAL_PKGS[@]} -gt 0 ]]; then
  check_set "Manual-only RHEL list (available-manual.txt — not auto-installed)" "${MANUAL_PKGS[@]}" || rc=1
fi
if [[ "${HAVE_RKE2}" == "1" && ${#RKE2_PKGS[@]} -gt 0 ]]; then
  check_set "RKE2 package list (rke2-extra.txt — not auto-installed)" "${RKE2_PKGS[@]}" || rc=1
fi

if [[ "${CHECK_GUI_GROUP}" == "1" ]]; then
  echo "---- Server with GUI group ----"
  gui_dl=$(mktemp -d /tmp/offline-gui-dl.XXXXXX)
  set +e
  dnf --setopt=reposdir=/etc/yum.repos.d/offline-check.d \
      --disablerepo="*" \
      --enablerepo="$GUI_REPOS" \
      groupinstall --downloadonly -y --downloaddir="$gui_dl" "Server with GUI" 2>&1
  gui_st=$?
  set -e
  gui_n=$(find "$gui_dl" -name "*.rpm" 2>/dev/null | wc -l)
  rm -rf "$gui_dl"
  if [[ $gui_st -eq 0 ]]; then
    echo "OK: Server with GUI resolves offline (would download $gui_n rpms)"
  else
    echo "FAIL: Server with GUI could not resolve offline (dnf exit $gui_st)" >&2
    rc=1
  fi
fi

exit $rc
'

echo
echo "Note: airgap-setup-2-install.sh installs from the same packages/*.txt lists."
echo "      Re-run 01 and 02 after list changes."
