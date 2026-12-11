#!/usr/bin/env bash
# Download EPEL packages into out/offline-repo/EPEL (download + createrepo only).
# Release package install is handled by ensure-container.sh.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"
LIB="$ROOT/scripts/lib"
# shellcheck source=scripts/lib/common.sh
source "$LIB/common.sh"
load_config_env "$ROOT"

PKG_FILE="${1:-$ROOT/packages/epel-extra.txt}"
EPEL_DIR="$REPO_DIR/EPEL"

if [[ ! -f "$PKG_FILE" ]]; then
  echo "Package list not found: $PKG_FILE" >&2
  exit 1
fi

mapfile -t PKGS < <(read_pkg_list "$PKG_FILE")
if [[ ${#PKGS[@]} -eq 0 ]]; then
  echo "No packages listed in $PKG_FILE" >&2
  exit 1
fi

echo "Packages to fetch from EPEL: ${PKGS[*]}"
mkdir -p "$EPEL_DIR/Packages"

if [[ "${AIRGAP_CONTAINER_READY:-0}" != "1" ]]; then
  # shellcheck disable=SC1091
  source "$LIB/ensure-container.sh"
fi

if ! docker exec -u 0 "$CONTAINER_NAME" rpm -q epel-release >/dev/null 2>&1; then
  echo "ERROR: epel-release not installed in container (ensure-container should have installed it)" >&2
  exit 1
fi

pkg_args="${PKGS[*]}"
echo "==> Resolve EPEL deps; download only what the offline trees lack -> /repo/EPEL/Packages"
# stage_closure (lib/common.sh) runs inside the container.
docker exec -u 0 -e "PKG_ARGS=${pkg_args}" "$CONTAINER_NAME" bash -lc "$(declare -f stage_closure)"'
  set -euo pipefail
  trap "rm -rf /repo/EPEL/Packages.staging" EXIT
  # keep: the RPM Fusion and RKE2 stages skip RPMs that EPEL holds, so EPEL
  # must not drop any (a dep they rely on would vanish from both trees).
  # shellcheck disable=SC2086
  stage_closure /repo/EPEL keep "/repo/BaseOS /repo/AppStream /repo/CodeReadyBuilder" \
    -- --setopt=reposdir=/etc/yum.repos.d --enablerepo=epel \
    -- ${PKG_ARGS}
  createrepo_c /repo/EPEL
  echo "EPEL: $(du -sh /repo/EPEL | cut -f1)  rpms=$(find /repo/EPEL/Packages -name "*.rpm" | wc -l)"
'

{
  echo "EPEL offline inventory — $(date -Is)"
  echo "Source list: $PKG_FILE"
  echo "Packages requested: ${PKGS[*]}"
  echo
  find "$EPEL_DIR/Packages" -name '*.rpm' -printf '%f\n' 2>/dev/null | sort
} > "$EPEL_DIR/INVENTORY.txt"

echo "Done. Offline EPEL: $EPEL_DIR"
