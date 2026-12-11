#!/usr/bin/env bash
# Rebuild repodata for offline trees from RPMs that *actually exist* on disk.
#
# Fixes: "Package from local repository has incorrect checksum" /
#        "Error opening ...rpm: No such file or directory"
# when reposync used -n (newest-only) but kept full CDN metadata.
#
# Note: We intentionally do NOT re-inject modules.yaml. CDN modules metadata +
# newest-only package sets often desync; offline installs use module_hotfixes=1.
#
# Usage:
#   ./scripts/lib/rebuild-offline-repodata.sh
#   ./scripts/lib/rebuild-offline-repodata.sh BaseOS AppStream
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
load_config_env "$ROOT"

if [[ $# -gt 0 ]]; then
  TARGETS=("$@")
else
  TARGETS=()
  for d in BaseOS AppStream CodeReadyBuilder EPEL RPMFusion RKE2; do
    [[ -d "$REPO_DIR/$d" ]] && TARGETS+=("$d")
  done
fi

if [[ ${#TARGETS[@]} -eq 0 ]]; then
  echo "No repo trees under $REPO_DIR" >&2
  exit 1
fi

# rebuild_repodata <dest>
#   Regenerate <dest>/repodata from the RPMs on disk. Written once: the host
#   calls it directly, and rebuild_in_container ships it into the container
#   with declare -f.
rebuild_repodata() {
  local dest="$1" comps_src tmp
  local -a comps_arg=()
  [[ -d "$dest" ]] || { echo "missing $dest" >&2; return 1; }
  # Drop any previous modules record (can corrupt dnf if gzipped twice / mismatched)
  if [[ -d "$dest/repodata" ]] && command -v modifyrepo_c >/dev/null 2>&1; then
    modifyrepo_c --remove modules "$dest/repodata" 2>/dev/null || true
  fi
  rm -f "$dest/repodata/"*modules* 2>/dev/null || true
  # Optional comps for groups
  comps_src="$(find "$dest/repodata" -name '*comps*.xml*' ! -name '*modules*' 2>/dev/null | head -1 || true)"
  if [[ -z "$comps_src" && -f "$dest/comps.xml" ]]; then
    comps_src="$dest/comps.xml"
  fi
  tmp="$(mktemp -d)"
  if [[ -n "$comps_src" && -f "$comps_src" ]]; then
    case "$comps_src" in
      *.gz) gunzip -c "$comps_src" > "$tmp/comps.xml" && comps_arg=(-g "$tmp/comps.xml") ;;
      *.xml) comps_arg=(-g "$comps_src") ;;
    esac
  fi
  createrepo_c --workers "$(nproc 2>/dev/null || echo 2)" "${comps_arg[@]}" "$dest"
  rm -rf "$tmp"
  # Ensure modules not left behind from --update leftovers
  rm -f "$dest/repodata/"*modules* 2>/dev/null || true
  if command -v modifyrepo_c >/dev/null 2>&1; then
    modifyrepo_c --remove modules "$dest/repodata" 2>/dev/null || true
  fi
  echo "   rpms=$(find "$dest" -name '*.rpm' | wc -l) repodata ok"
}

rebuild_in_container() {
  local name="$1"
  echo "==> Rebuild repodata: $name"
  # \$1 stays literal here and is expanded by the container shell
  docker exec -u 0 "$CONTAINER_NAME" bash -lc \
    "set -euo pipefail; $(declare -f rebuild_repodata); rebuild_repodata \"\$1\"" \
    _ "/repo/$name"
}

if docker ps --format '{{.Names}}' | grep -qx "$CONTAINER_NAME"; then
  for t in "${TARGETS[@]}"; do
    rebuild_in_container "$t"
  done
else
  echo "Container $CONTAINER_NAME not running — using host createrepo_c if available"
  command -v createrepo_c >/dev/null 2>&1 || { echo "Need container or createrepo_c" >&2; exit 1; }
  for t in "${TARGETS[@]}"; do
    echo "==> Rebuild repodata (host): $t"
    rebuild_repodata "$REPO_DIR/$t"
  done
fi

echo
echo "Done. Re-run: ./scripts/01-fetch-offline-content.sh --only-check"
