#!/usr/bin/env bash
# Download RPM Fusion packages into out/offline-repo/RPMFusion (download + createrepo only).
# Release package install is handled by ensure-container.sh.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"
LIB="$ROOT/scripts/lib"
# shellcheck source=scripts/lib/common.sh
source "$LIB/common.sh"
load_config_env "$ROOT"

PKG_FILE="${1:-$ROOT/packages/rpmfusion-extra.txt}"
FUSION_DIR="$REPO_DIR/RPMFusion"

if [[ ! -f "$PKG_FILE" ]]; then
  echo "Package list not found: $PKG_FILE" >&2
  exit 1
fi

mapfile -t PKGS < <(read_pkg_list "$PKG_FILE")
if [[ ${#PKGS[@]} -eq 0 ]]; then
  echo "No packages listed in $PKG_FILE" >&2
  exit 1
fi

echo "Packages to fetch from RPM Fusion: ${PKGS[*]}"
mkdir -p "$FUSION_DIR/Packages"

if [[ "${AIRGAP_CONTAINER_READY:-0}" != "1" ]]; then
  # shellcheck disable=SC1091
  source "$LIB/ensure-container.sh"
fi

if ! docker exec -u 0 "$CONTAINER_NAME" rpm -q rpmfusion-free-release >/dev/null 2>&1; then
  echo "ERROR: rpmfusion-free-release not installed (ensure-container should have installed it)" >&2
  exit 1
fi

RPMFUSION_SKIP_NONFREE="${RPMFUSION_SKIP_NONFREE:-0}"
pkg_args="${PKGS[*]}"
echo "==> dnf download --resolve --alldeps -> /repo/RPMFusion/Packages"
docker exec -u 0 \
  -e "PKG_ARGS=${pkg_args}" \
  -e "RPMFUSION_SKIP_NONFREE=${RPMFUSION_SKIP_NONFREE}" \
  "$CONTAINER_NAME" bash -lc '
  set -euo pipefail
  stage="/repo/RPMFusion/Packages.staging"
  free_only="/repo/RPMFusion/.free-only"
  skip_nonfree="${RPMFUSION_SKIP_NONFREE:-0}"
  cleanup() { rm -rf "$stage"; }
  trap cleanup EXIT
  rm -rf "$stage"
  mkdir -p "$stage"
  # Seed with hardlinks to the current tree so dnf download skips RPMs already
  # present. With nonfree excluded, seed only from a tree that was itself
  # fetched free-only (marked by .free-only): an older tree may hold nonfree
  # RPMs, and there is no reliable way to tell them apart by filename.
  if [[ -d /repo/RPMFusion/Packages ]] && [[ "$skip_nonfree" != "1" || -e "$free_only" ]]; then
    cp -al /repo/RPMFusion/Packages/. "$stage/"
  fi
  cd "$stage"
  repo_args=(--enablerepo=epel --enablerepo=rpmfusion-free*)
  if [[ "$skip_nonfree" != "1" ]]; then
    repo_args+=(--enablerepo=rpmfusion-nonfree*)
  else
    # Not enabling is not enough: an installed nonfree release enables its repos.
    repo_args+=("--disablerepo=rpmfusion-nonfree*")
  fi
  # shellcheck disable=SC2086
  dnf -y download --resolve --alldeps \
    --setopt=reposdir=/etc/yum.repos.d \
    "${repo_args[@]}" \
    ${PKG_ARGS}
  find "$stage" -mindepth 2 -name "*.rpm" -type f \
    -exec mv -n {} "$stage/" \; 2>/dev/null || true
  pruned=0
  for rpm in "$stage"/*.rpm; do
    [[ -f "$rpm" ]] || continue
    base=$(basename "$rpm")
    if find /repo/BaseOS /repo/AppStream /repo/CodeReadyBuilder /repo/EPEL \
         -name "$base" 2>/dev/null | grep -q .; then
      rm -f "$rpm"; pruned=$((pruned+1))
    fi
  done
  echo "  pruned $pruned duplicate RPMs"
  rm -f "$free_only"
  rm -rf /repo/RPMFusion/Packages
  mv "$stage" /repo/RPMFusion/Packages
  if [[ "$skip_nonfree" == "1" ]]; then
    touch "$free_only"
  fi
  createrepo_c /repo/RPMFusion
  echo "RPMFusion: $(du -sh /repo/RPMFusion | cut -f1)  rpms=$(find /repo/RPMFusion/Packages -name "*.rpm" | wc -l)"
  for p in ${PKG_ARGS}; do
    if find /repo/RPMFusion/Packages -name "${p}*.rpm" | grep -q .; then
      echo "  OK leaf: $p"
    else
      echo "  WARN: no rpm matching $p" >&2
    fi
  done
'

{
  echo "RPM Fusion offline inventory — $(date -Is)"
  echo "Source list: $PKG_FILE"
  echo "Packages requested: ${PKGS[*]}"
  echo
  find "$FUSION_DIR/Packages" -name '*.rpm' -printf '%f\n' 2>/dev/null | sort
} > "$FUSION_DIR/INVENTORY.txt"

echo "Done. Offline RPM Fusion: $FUSION_DIR"
