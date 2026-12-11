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
echo "==> Resolve RPM Fusion deps; download only what the offline trees lack -> /repo/RPMFusion/Packages"
docker exec -u 0 \
  -e "PKG_ARGS=${pkg_args}" \
  -e "RPMFUSION_SKIP_NONFREE=${RPMFUSION_SKIP_NONFREE}" \
  "$CONTAINER_NAME" bash -lc '
  set -euo pipefail
  stage="/repo/RPMFusion/Packages.staging"
  current="/repo/RPMFusion/Packages"
  urls="$(mktemp)"
  cleanup() { rm -rf "$stage" "$urls"; }
  trap cleanup EXIT
  rm -rf "$stage"
  mkdir -p "$stage" "$current"
  cd "$stage"
  repo_args=(--setopt=reposdir=/etc/yum.repos.d --enablerepo=epel --enablerepo=rpmfusion-free*)
  if [[ "${RPMFUSION_SKIP_NONFREE:-0}" != "1" ]]; then
    repo_args+=(--enablerepo=rpmfusion-nonfree*)
  else
    # Not enabling is not enough: an installed nonfree release enables its repos.
    repo_args+=("--disablerepo=rpmfusion-nonfree*")
  fi

  # 1) Resolve the full dependency closure. --url prints locations, downloads nothing.
  # shellcheck disable=SC2086
  dnf -q download --url --resolve --alldeps "${repo_args[@]}" ${PKG_ARGS} > "$urls"

  # 2) Sort each RPM of the closure:
  #    - already in a RHEL/EPEL tree: ships on the same media, not needed here
  #      (most of the closure: glibc, mesa, qt5, ...; these used to be downloaded
  #      and deleted on every run)
  #    - already in the current RPM Fusion tree: hardlinked into the stage
  #    - otherwise: downloaded below
  #    The stage ends up holding exactly what the list needs, so RPMs it no longer
  #    needs (old versions, or nonfree ones after RPMFUSION_SKIP_NONFREE=1) are
  #    dropped. Nothing else dedupes against RPMFusion, so that is safe.
  declare -A in_media=()
  while IFS= read -r f; do in_media[${f##*/}]=1; done < <(
    find /repo/BaseOS /repo/AppStream /repo/CodeReadyBuilder /repo/EPEL -name "*.rpm" 2>/dev/null)
  declare -A seen=()
  need=() missing=() n_media=0 n_reused=0
  while IFS= read -r url; do
    base="${url##*/}"
    [[ "$base" == *.rpm ]] || continue
    # The same build can be listed once per repo that carries it.
    [[ -z "${seen[$base]:-}" ]] || continue
    seen[$base]=1
    if [[ -n "${in_media[$base]:-}" ]]; then
      n_media=$((n_media+1)); continue
    fi
    need+=("$base")
    if [[ -f "$current/$base" ]]; then
      ln "$current/$base" "$stage/$base"; n_reused=$((n_reused+1))
    else
      missing+=("${base%.rpm}")
    fi
  done < "$urls"
  echo "  $((n_media + ${#need[@]})) RPMs in the closure: $n_media already in RHEL/EPEL trees," \
       "$n_reused already here, ${#missing[@]} to download"

  # 3) Download only the missing ones, by exact name-version-release.arch.
  if [[ ${#missing[@]} -gt 0 ]]; then
    dnf -y download "${repo_args[@]}" "${missing[@]}"
    find "$stage" -mindepth 2 -name "*.rpm" -type f \
      -exec mv -n {} "$stage/" \; 2>/dev/null || true
  fi
  for base in "${need[@]}"; do
    [[ -f "$stage/$base" ]] || { echo "ERROR: $base missing after download" >&2; exit 1; }
  done

  rm -rf "$current"
  mv "$stage" "$current"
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
