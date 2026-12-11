#!/usr/bin/env bash
# Quick snapshot of container state and offline repository trees on the build host.
#
#   ./scripts/status-reposync.sh
#   ./scripts/status-reposync.sh path/to/optional.log
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"
load_config_env "$ROOT"

LOG_ARG="${1:-}"

echo "=== $(date -Is) ==="
if docker ps --format '{{.Names}}' 2>/dev/null | grep -qx "$CONTAINER_NAME"; then
  echo "container: $CONTAINER_NAME UP"
  docker top "$CONTAINER_NAME" 2>/dev/null | awk 'NR==1 || /dnf|reposync|createrepo/' | head -8 || true
elif docker ps -a --format '{{.Names}}' 2>/dev/null | grep -qx "$CONTAINER_NAME"; then
  echo "container: $CONTAINER_NAME stopped (preserved for reuse)"
else
  echo "container: $CONTAINER_NAME absent"
fi

echo
echo "repo dir: $REPO_DIR"
du -sh "$REPO_DIR" 2>/dev/null || true
for d in BaseOS AppStream CodeReadyBuilder EPEL RPMFusion RKE2; do
  if [[ -d "$REPO_DIR/$d" ]]; then
    rpms="$(find "$REPO_DIR/$d" -name '*.rpm' 2>/dev/null | wc -l)"
    sz="$(du -sh "$REPO_DIR/$d" 2>/dev/null | awk '{print $1}')"
    meta="no-repodata"
    [[ -d "$REPO_DIR/$d/repodata" ]] && meta="repodata-ok"
    printf '  %-18s %-7s rpms=%-6s (%s)\n' "$d" "$sz" "$rpms" "$meta"
  else
    printf '  %-18s (missing)\n' "$d"
  fi
done
if [[ -d "$REPO_DIR/python-wheels" ]]; then
  whls="$(find "$REPO_DIR/python-wheels" -maxdepth 1 -type f \( -name '*.whl' -o -name '*.tar.gz' -o -name '*.zip' \) 2>/dev/null | wc -l)"
  sz="$(du -sh "$REPO_DIR/python-wheels" 2>/dev/null | awk '{print $1}')"
  printf '  %-18s %-7s artifacts=%s\n' "python-wheels" "$sz" "$whls"
else
  printf '  %-18s (missing)\n' "python-wheels"
fi

if [[ -n "$LOG_ARG" && -f "$LOG_ARG" ]]; then
  echo
  echo "log: $LOG_ARG"
  if grep -qE 'Command line error|Error:' "$LOG_ARG"; then
    echo "status: error present in log (see tail)"
  fi
  echo "--- tail ---"
  tail -15 "$LOG_ARG"
fi

echo
df -h "$ROOT" | tail -1
