#!/usr/bin/env bash
# Install third-party CLI tools from the local offline mirror. Safe to re-run.
# Called by airgap-setup-2-install.sh.
#
#   sudo install-binary-tools.sh [/var/lib/offline-repos/binary-tools]
#
# Reads <src>/binary-tools.txt (name version kind sha256 url [member]) and <src>/files/.
# Per entry: verify sha256, then
#   bin | tar.gz | zip  -> ${BIN_DIR}/<name>
#   helm-plugin         -> ${HELM_PLUGINS_DIR}/<dir>  (install hooks are not run)
# Then trust every installed executable with fapolicyd and run a version check per tool.
#
# Also writes /etc/profile.d/airgap-binary-tools.sh (PATH, HELM_PLUGINS) and symlinks
# plugins into root's default Helm plugin dir so they resolve under sudo.
#
# Env:
#   LOCAL_REPO_ROOT        default /var/lib/offline-repos
#   BIN_DIR                default /usr/local/bin
#   HELM_PLUGINS_DIR       default /usr/local/share/helm/plugins
#   FAPOLICYD_TRUST_FILE   default airgap-binary-tools  (/etc/fapolicyd/trust.d/<name>)
set -euo pipefail

if [[ "$(id -u)" -ne 0 ]]; then
  echo "Run as root" >&2
  exit 1
fi

LOCAL_REPO_ROOT="${LOCAL_REPO_ROOT:-/var/lib/offline-repos}"
SRC="${1:-$LOCAL_REPO_ROOT/binary-tools}"
BIN_DIR="${BIN_DIR:-/usr/local/bin}"
HELM_PLUGINS_DIR="${HELM_PLUGINS_DIR:-/usr/local/share/helm/plugins}"
TRUST_NAME="${FAPOLICYD_TRUST_FILE:-airgap-binary-tools}"
PROFILE_SNIPPET=/etc/profile.d/airgap-binary-tools.sh
ROOT_HELM_PLUGINS=/root/.local/share/helm/plugins

LIST="$SRC/binary-tools.txt"
FILES="$SRC/files"

log() { echo "==> $*"; }

if [[ ! -f "$LIST" ]]; then
  echo "ERROR: $LIST not found — was binary-tools/ staged on the media?" >&2
  echo "On build host: ./scripts/01-fetch-offline-content.sh (or scripts/lib/fetch-binary-tools.sh)" >&2
  exit 1
fi

# Not LINES: bash 5 overwrites that with the terminal height (checkwinsize).
mapfile -t TOOL_LINES < <(sed -e 's/#.*$//' -e '/^[[:space:]]*$/d' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "$LIST")
if [[ ${#TOOL_LINES[@]} -eq 0 ]]; then
  log "No binary tools listed in $LIST (skip)"
  exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

install -d -m 0755 -o root -g root "$BIN_DIR" "$HELM_PLUGINS_DIR"

INSTALLED_EXEC=()   # every installed executable (for fapolicyd)
BIN_TOOLS=()        # names installed into BIN_DIR (for version checks)
PLUGIN_DIRS=()      # plugin directory names under HELM_PLUGINS_DIR
fail=0

for line in "${TOOL_LINES[@]}"; do
  read -r name version kind sha url member <<<"$line"
  asset="$FILES/${name}-${version}-${url##*/}"

  if [[ ! -f "$asset" ]]; then
    echo "ERROR: $name: missing $asset" >&2
    fail=1; continue
  fi
  if [[ "$(sha256sum "$asset" | awk '{print $1}')" != "$sha" ]]; then
    echo "ERROR: $name: sha256 mismatch for $asset (corrupt media?)" >&2
    fail=1; continue
  fi

  work="$TMP/$name"
  mkdir -p "$work"

  case "$kind" in
    bin)
      install -m 0755 -o root -g root "$asset" "$BIN_DIR/$name"
      INSTALLED_EXEC+=("$BIN_DIR/$name"); BIN_TOOLS+=("$name")
      ;;
    tar.gz|zip)
      if [[ "$kind" == zip ]]; then
        command -v unzip >/dev/null 2>&1 || { echo "ERROR: $name: unzip not installed (required.txt)" >&2; fail=1; continue; }
        unzip -q -o "$asset" -d "$work"
      else
        tar -xzf "$asset" -C "$work" --no-same-owner
      fi
      inner="${member:-$name}"
      src_bin="$(find "$work" -type f -name "$inner" | head -1)"
      if [[ -z "$src_bin" ]]; then
        echo "ERROR: $name: no file named '$inner' inside $(basename "$asset")" >&2
        fail=1; continue
      fi
      install -m 0755 -o root -g root "$src_bin" "$BIN_DIR/$name"
      INSTALLED_EXEC+=("$BIN_DIR/$name"); BIN_TOOLS+=("$name")
      ;;
    helm-plugin)
      tar -xzf "$asset" -C "$work" --no-same-owner
      mapfile -t manifests < <(find "$work" -mindepth 2 -maxdepth 2 -type f -name plugin.yaml)
      if [[ ${#manifests[@]} -ne 1 ]]; then
        echo "ERROR: $name: expected one <dir>/plugin.yaml in $(basename "$asset"), found ${#manifests[@]}" >&2
        fail=1; continue
      fi
      pdir="$(dirname "${manifests[0]}")"
      pname="$(basename "$pdir")"
      # Stage beside the target, then swap
      rm -rf "$HELM_PLUGINS_DIR/.$pname.new"
      cp -a "$pdir" "$HELM_PLUGINS_DIR/.$pname.new"
      chown -R root:root "$HELM_PLUGINS_DIR/.$pname.new"
      chmod -R u+rwX,go+rX,go-w "$HELM_PLUGINS_DIR/.$pname.new"
      rm -rf "$HELM_PLUGINS_DIR/$pname"
      mv "$HELM_PLUGINS_DIR/.$pname.new" "$HELM_PLUGINS_DIR/$pname"
      while IFS= read -r f; do
        INSTALLED_EXEC+=("$f")
      done < <(find "$HELM_PLUGINS_DIR/$pname" -type f -perm /111)
      PLUGIN_DIRS+=("$pname")
      ;;
  esac
  echo "  installed  $name $version ($kind)"
done

# Login-shell environment. BIN_DIR is appended so RPM binaries stay first on PATH.
{
  echo "# Installed by install-binary-tools.sh — third-party CLI tools from the offline media."
  echo "# RHEL \`sudo -i\` starts from sudoers secure_path, which lacks $BIN_DIR."
  echo "case \":\${PATH}:\" in *:$BIN_DIR:*) ;; *) PATH=\"\${PATH}:$BIN_DIR\"; export PATH ;; esac"
  if [[ ${#PLUGIN_DIRS[@]} -gt 0 ]]; then
    echo "# System-wide Helm plugins (helm-diff for helmfile). Respect a user's own HELM_PLUGINS."
    echo "if [ -z \"\${HELM_PLUGINS:-}\" ]; then HELM_PLUGINS=$HELM_PLUGINS_DIR; export HELM_PLUGINS; fi"
  fi
} > "$PROFILE_SNIPPET"
chmod 0644 "$PROFILE_SNIPPET"

# Plain sudo has no HELM_PLUGINS: symlink plugins into root's default plugin dir
if [[ ${#PLUGIN_DIRS[@]} -gt 0 ]]; then
  install -d -m 0700 /root/.local /root/.local/share
  install -d -m 0755 /root/.local/share/helm "$ROOT_HELM_PLUGINS"
  for p in "${PLUGIN_DIRS[@]}"; do
    link="$ROOT_HELM_PLUGINS/$p"
    if [[ -e "$link" && ! -L "$link" ]]; then
      echo "WARN: $link exists and is not a symlink — leaving it (root may use an older copy)" >&2
    else
      ln -sfn "$HELM_PLUGINS_DIR/$p" "$link"
    fi
  done
fi

command -v restorecon >/dev/null 2>&1 && \
  restorecon -R "$BIN_DIR" "$HELM_PLUGINS_DIR" "$PROFILE_SNIPPET" 2>/dev/null || true

# fapolicyd trusts only RPM-owned files by default. Rebuild the trust file from scratch
# so upgrades (new hashes) and removed tools are handled.
if command -v fapolicyd-cli >/dev/null 2>&1; then
  log "Trusting ${#INSTALLED_EXEC[@]} executables with fapolicyd (trust.d/$TRUST_NAME)"
  rm -f "/etc/fapolicyd/trust.d/$TRUST_NAME"
  for f in "${INSTALLED_EXEC[@]}"; do
    # Non-fatal: the version checks below catch a real denial
    fapolicyd-cli --file add "$f" --trust-file "$TRUST_NAME" >/dev/null || \
      echo "WARN: fapolicyd-cli --file add $f failed (already trusted elsewhere?)" >&2
  done
  # Daemon running (systemd or not) <=> its control FIFO exists
  if [[ -p /run/fapolicyd/fapolicyd.fifo ]] || systemctl is-active --quiet fapolicyd 2>/dev/null; then
    fapolicyd-cli --update >/dev/null || {
      echo "WARN: fapolicyd-cli --update failed; try: systemctl restart fapolicyd" >&2; }
  fi
else
  log "fapolicyd-cli not present — skipping trust entries"
fi

# Version checks (tools differ in how they report a version)
log "Verifying"
for name in "${BIN_TOOLS[@]}"; do
  exe="$BIN_DIR/$name"
  out=""
  probes=("--version" "version --client" "version")
  # sops --version checks GitHub for updates and stalls offline
  [[ "$name" == sops ]] && probes=("--version --disable-version-check")
  for args in "${probes[@]}"; do
    # shellcheck disable=SC2086
    if out="$(timeout 20 "$exe" $args 2>&1 </dev/null)"; then
      break
    fi
    out=""
  done
  if [[ -n "$out" ]]; then
    printf '  OK    %-10s %s\n' "$name" "$(head -1 <<<"$out" | cut -c1-90)"
  else
    printf '  FAIL  %-10s (did not run — see: journalctl -u fapolicyd -b | tail)\n' "$name" >&2
    fail=1
  fi
done

if [[ ${#PLUGIN_DIRS[@]} -gt 0 ]]; then
  if [[ -x "$BIN_DIR/helm" ]]; then
    HELM_PLUGINS="$HELM_PLUGINS_DIR" "$BIN_DIR/helm" plugin list 2>/dev/null | sed 's/^/  /' || true
    if [[ " ${PLUGIN_DIRS[*]} " == *" diff "* ]]; then
      # As under sudo: no HELM_PLUGINS, resolved through the /root symlink
      if out="$(env -u HELM_PLUGINS HOME=/root "$BIN_DIR/helm" diff version 2>&1)"; then
        printf '  OK    %-10s %s\n' "helm-diff" "$(head -1 <<<"$out")"
      else
        printf '  FAIL  %-10s %s\n' "helm-diff" "$(head -1 <<<"$out")" >&2
        fail=1
      fi
    fi
  else
    echo "WARN: helm not installed into $BIN_DIR — cannot verify Helm plugins" >&2
  fi
fi

if [[ "$fail" -ne 0 ]]; then
  echo "ERROR: binary tools install finished with errors" >&2
  exit 1
fi
log "Binary tools installed into $BIN_DIR (Helm plugins: $HELM_PLUGINS_DIR)"
echo "  New shells pick up HELM_PLUGINS from $PROFILE_SNIPPET (or: source $PROFILE_SNIPPET)"
