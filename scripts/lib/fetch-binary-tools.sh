#!/usr/bin/env bash
# Stage third-party CLI tools that have no RHEL/EPEL RPM (pinned upstream release assets).
#
# List:   packages/binary-tools.txt   (name version kind sha256 url [member])
# Output: out/offline-repo/binary-tools/
#           files/<name>-<version>-<asset>   downloaded assets (sha256-verified)
#           binary-tools.txt                 copy of the list (the target installer reads this)
#           SHA256SUMS                       sha256sum -c format, relative to files/
#           INVENTORY.txt
#
# Runs on the build host (curl + sha256sum, no container).
# Target side: scripts/install-binary-tools.sh.
#
#   ./scripts/lib/fetch-binary-tools.sh [list-file]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
load_config_env "$ROOT"

LIST="${1:-${BINARY_TOOLS_FILE:-$ROOT/packages/binary-tools.txt}}"
[[ "$LIST" != /* ]] && LIST="$ROOT/${LIST#./}"
OUT="$REPO_DIR/binary-tools"
FILES="$OUT/files"

for t in curl sha256sum; do
  command -v "$t" >/dev/null 2>&1 || { echo "ERROR: $t required on build host" >&2; exit 1; }
done
if [[ ! -f "$LIST" ]]; then
  echo "Binary tool list not found: $LIST" >&2
  exit 1
fi

# Not LINES: bash 5 overwrites that with the terminal height (checkwinsize).
mapfile -t TOOL_LINES < <(read_pkg_list "$LIST")
if [[ ${#TOOL_LINES[@]} -eq 0 ]]; then
  echo "No tools listed in $LIST" >&2
  exit 1
fi

# Validate the whole list before downloading anything
declare -A SEEN=()
bad=0
for line in "${TOOL_LINES[@]}"; do
  read -r name version kind sha url member extra <<<"$line"
  if [[ -z "${url:-}" || -n "${extra:-}" ]]; then
    echo "ERROR: expected 5-6 columns (name version kind sha256 url [member]): $line" >&2
    bad=1; continue
  fi
  case "$kind" in
    bin|tar.gz|zip|helm-plugin) ;;
    *) echo "ERROR: $name: unknown kind '$kind' (bin | tar.gz | zip | helm-plugin)" >&2; bad=1 ;;
  esac
  if [[ -n "${member:-}" && "$kind" != tar.gz && "$kind" != zip ]]; then
    echo "ERROR: $name: member column only applies to tar.gz / zip" >&2
    bad=1
  fi
  if [[ ! "$sha" =~ ^[0-9a-f]{64}$ ]]; then
    echo "ERROR: $name: sha256 must be 64 lowercase hex chars (got '$sha')" >&2
    bad=1
  fi
  if [[ "$url" != https://* ]]; then
    echo "ERROR: $name: url must be https://" >&2
    bad=1
  fi
  if [[ -n "${SEEN[$name]:-}" ]]; then
    echo "ERROR: duplicate tool name: $name" >&2
    bad=1
  fi
  SEEN[$name]=1
done
[[ "$bad" -eq 0 ]] || exit 1

mkdir -p "$FILES"
declare -A KEEP=()
: > "$OUT/SHA256SUMS.tmp"

# No progress meter (-sS): one status line per tool, and curl's error text is
# captured for the summary. Fail on connect timeouts and stalled transfers
# (<1 KiB/s for 60s) so they get retried instead of hanging.
CURL_OPTS=(-fsSL --proto '=https' --tlsv1.2 --connect-timeout 30
           --speed-limit 1024 --speed-time 60 --retry 3 --retry-delay 2)
# Plain --retry skips resets and truncated transfers; newer curl can retry those too.
curl_help="$(curl --help all 2>/dev/null || true)"
if grep -q -- '--retry-all-errors' <<<"$curl_help"; then
  CURL_OPTS+=(--retry-all-errors)        # curl >= 7.71
elif grep -q -- '--retry-connrefused' <<<"$curl_help"; then
  CURL_OPTS+=(--retry-connrefused)       # curl >= 7.52 (e.g. RHEL 8)
fi
curl_err="$(mktemp)"
trap 'rm -f "$curl_err"' EXIT

FAILED_TOOL=() FAILED_REASON=() FAILED_URL=()
record_failure() {  # <name version> <reason> <url>
  FAILED_TOOL+=("$1") FAILED_REASON+=("$2") FAILED_URL+=("$3")
  echo "FAILED (details at the end)"
}

for line in "${TOOL_LINES[@]}"; do
  read -r name version kind sha url _ <<<"$line"
  asset="${name}-${version}-${url##*/}"
  dest="$FILES/$asset"
  KEEP[$asset]=1

  if [[ -f "$dest" ]] && [[ "$(sha256sum "$dest" | awk '{print $1}')" == "$sha" ]]; then
    printf '  %-10s %-12s %s\n' "$name" "$version" "cached"
  else
    printf '  %-10s %-12s %s' "$name" "$version" "downloading ... "
    rm -f "$dest.part"
    rc=0
    curl "${CURL_OPTS[@]}" -o "$dest.part" "$url" 2>"$curl_err" || rc=$?
    if [[ "$rc" -ne 0 ]]; then
      msg="$(grep -v '^[[:space:]]*$' "$curl_err" | tail -n 1)"
      record_failure "$name $version" "download failed: ${msg:-curl exit $rc}" "$url"
      rm -f "$dest.part"; continue
    fi
    got="$(sha256sum "$dest.part" | awk '{print $1}')"
    if [[ "$got" != "$sha" ]]; then
      record_failure "$name $version" "sha256 mismatch: expected $sha, got $got" "$url"
      rm -f "$dest.part"; continue
    fi
    mv -f "$dest.part" "$dest"
    echo "OK ($(du -h "$dest" | cut -f1))"
  fi
  printf '%s  %s\n' "$sha" "$asset" >> "$OUT/SHA256SUMS.tmp"
done

if [[ ${#FAILED_TOOL[@]} -gt 0 ]]; then
  rm -f "$OUT/SHA256SUMS.tmp"
  {
    echo
    echo "ERROR: ${#FAILED_TOOL[@]} of ${#TOOL_LINES[@]} binary tools failed:"
    for i in "${!FAILED_TOOL[@]}"; do
      echo "  ${FAILED_TOOL[$i]}: ${FAILED_REASON[$i]}"
      echo "    ${FAILED_URL[$i]}"
    done
    echo "Tools that verified are kept; nothing was pruned and SHA256SUMS was not updated."
    echo "Fix or retry, then re-run just this step: bash scripts/lib/fetch-binary-tools.sh${1:+ $1}"
  } >&2
  exit 1
fi

# Drop assets no longer in the list (old versions)
for f in "$FILES"/*; do
  [[ -f "$f" ]] || continue
  b="$(basename "$f")"
  if [[ -z "${KEEP[$b]:-}" ]]; then
    echo "  prune        $b"
    rm -f "$f"
  fi
done

mv -f "$OUT/SHA256SUMS.tmp" "$OUT/SHA256SUMS"
cp -f "$LIST" "$OUT/binary-tools.txt"
{
  echo "Binary tools offline inventory — $(date -Is)"
  echo "List: ${LIST#"$ROOT"/}"
  echo
  for line in "${TOOL_LINES[@]}"; do
    read -r name version kind _ url _ <<<"$line"
    printf '%-12s %-10s %-12s %s\n' "$name" "$version" "$kind" "$url"
  done
} > "$OUT/INVENTORY.txt"

echo "Binary tools: $(du -sh "$OUT" | cut -f1)  tools=${#TOOL_LINES[@]}  -> $OUT"
echo "  On target: airgap-setup-2-install.sh runs install-binary-tools.sh"
