#!/usr/bin/env bash
# Shared helpers for the BUILD-HOST scripts only (01-04 and scripts/lib/*).
#
# Do NOT source this from target-facing helpers: those scripts are embedded
# verbatim into ks.cfg and/or copied standalone to /usr/local/sbin and the USB,
# so they must stay self-contained. Build-host scripts already source
# lib/ensure-container.sh, so sharing code here is safe.
#
# Usage:
#   source "$(dirname "${BASH_SOURCE[0]}")/common.sh"   # from a lib/ script
#   load_config_env "$ROOT"                             # or "$ROOT" 1 if required
#   mapfile -t PKGS < <(read_pkg_list "$PKG_FILE")

# read_pkg_list <file>
#   Emit one package/requirement per line from a list file: strip "#" comments,
#   trim surrounding whitespace, and drop blank lines. Missing file -> no output.
read_pkg_list() {
  local f="${1:-}"
  [[ -n "$f" && -f "$f" ]] || return 0
  sed -e 's/#.*$//' -e '/^[[:space:]]*$/d' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "$f"
}

# load_config_env <root> [required=0]
#   Sources <root>/config.env safely with set +u, normalizes REPO_DIR, and
#   defaults CONTAINER_NAME. Exits 1 if required=1 and config.env is missing.
load_config_env() {
  local root="$1" required="${2:-0}"
  if [[ -f "$root/config.env" ]]; then
    set +u
    # shellcheck disable=SC1091
    source "$root/config.env"
    set -u
  elif [[ "$required" -eq 1 ]]; then
    echo "Missing config.env — copy config.env.example first." >&2
    exit 1
  fi
  REPO_DIR="${REPO_DIR:-$root/out/offline-repo}"
  [[ "$REPO_DIR" != /* ]] && REPO_DIR="$root/${REPO_DIR#./}"
  CONTAINER_NAME="${CONTAINER_NAME:-rhel8-reposync}"
}

# read_target_scripts <root>
#   Emit target script basenames from scripts/target-scripts.list, the single
#   source of truth. It is tracked in git, so the build host has no fallback;
#   the one fallback list (for old media) is airgap_read_target_scripts in
#   scripts/airgap-common.sh on the target side. Returns 1 if the list is missing.
read_target_scripts() {
  local list="$1/scripts/target-scripts.list"
  if [[ ! -f "$list" ]]; then
    echo "ERROR: $list is missing (restore it from git)" >&2
    return 1
  fi
  read_pkg_list "$list"
}

# stage_operator_files <root> <dest>
#   Stage ks/ks.cfg, target scripts (pruning stale scripts), packages/*.txt,
#   and docs/*.md into <dest>.
stage_operator_files() {
  local root="$1" dest="$2"
  mkdir -p "$dest/ks" "$dest/scripts" "$dest/docs" "$dest/packages"

  if [[ -f "$root/out/ks.cfg" ]]; then
    cp -a "$root/out/ks.cfg" "$dest/ks/ks.cfg"
  else
    echo "WARN: out/ks.cfg missing — run ./scripts/02-build-kickstart-iso.sh" >&2
  fi

  local -a scripts=()
  mapfile -t scripts < <(read_target_scripts "$root")
  if [[ ${#scripts[@]} -eq 0 ]]; then
    echo "ERROR: no target scripts to stage (see scripts/target-scripts.list)" >&2
    return 1
  fi
  rm -f "$dest/scripts"/*.sh "$dest/scripts/target-scripts.list"
  cp -a "$root/scripts/target-scripts.list" "$dest/scripts/"
  local s
  for s in "${scripts[@]}"; do
    if [[ -f "$root/scripts/$s" ]]; then
      cp -a "$root/scripts/$s" "$dest/scripts/$s"
      chmod 755 "$dest/scripts/$s"
    else
      echo "WARN: target script missing: $s" >&2
    fi
  done

  rm -f "$dest/packages"/*.txt
  if [[ -d "$root/packages" ]]; then
    cp -a "$root/packages"/*.txt "$dest/packages/" 2>/dev/null || true
  fi

  rm -f "$dest/docs"/*.md
  if [[ -d "$root/docs" ]]; then
    cp -a "$root/docs"/*.md "$dest/docs/" 2>/dev/null || true
  fi
  [[ -f "$root/docs/OFFLINE-INSTALL.md" ]] && cp -a "$root/docs/OFFLINE-INSTALL.md" "$dest/OFFLINE-INSTALL.md"
  [[ -f "$root/README.md" ]] && cp -a "$root/README.md" "$dest/docs/PROJECT-README.md"
}

# write_readme_on_media <dest> <usb_label> <header_note>
#   Canonical README-ON-MEDIA.txt writer shared by USB prepare/update scripts.
write_readme_on_media() {
  local dest="$1" label="${2:-RHEL8OFFLINE}" note="${3:-RHEL 8.10 air-gapped media}"
  cat > "$dest/README-ON-MEDIA.txt" <<EOF
${note}
Updated: $(date -Is)
Repo filesystem label: ${label}

START HERE:
  docs/ROOT-HOME-README.md   (installed as /root/README.md on target)
  docs/OFFLINE-INSTALL.md    (also OFFLINE-INSTALL.md at partition root)

Layout:
  BaseOS/  AppStream/  CodeReadyBuilder/
  EPEL/                 # htop, nload, pv, keepassxc, rdesktop, ansible, …
  RPMFusion/            # ffmpeg, gstreamer codecs, vlc, exfat, …
  RKE2/                 # Rancher RKE2 RPMs (manual install: dnf install rke2-server)
  python-wheels/        # pipx, numpy, scapy, … (offline pip)
  packages/             # required.txt, epel-extra.txt, python-extra.txt, …
  docs/                 # ROOT-HOME-README, OFFLINE-INSTALL, ADDING-PACKAGES, …
  scripts/              # all target helpers (airgap-setup-*, authorize, update, …)
  ks/ks.cfg

Quick start on installed system (two steps):
  sudo authorize-offline-usb.sh
  sudo mount-offline-usb.sh
  sudo bash /mnt/rhel8offline/scripts/airgap-setup-1-copy-mirror.sh   # STEP 1 of 2
  sudo umount /mnt/rhel8offline
  # unplug USB, then:
  sudo airgap-setup-2-install.sh                                      # STEP 2 of 2

Day-to-day (no USB): see /root/README.md
  sudo offline-repo-status.sh
  sudo dnf install <package>
EOF
}

# stage_closure <tree> <exact|keep> "<dedupe dirs>" -- <dnf repo args...> -- <package specs...>
#   Runs INSIDE the reposync container: callers ship it with
#     docker exec ... bash -lc "$(declare -f stage_closure)"'...body...'
#   so it must stay self-contained (no other helpers from this file).
#
#   Builds <tree>/Packages.staging from the dependency closure of the specs and
#   swaps it in as <tree>/Packages, downloading as little as possible:
#   - RPMs already in any dedupe dir (e.g. the RHEL trees) are skipped: they ship
#     on the same media. dnf download --resolve --alldeps would fetch them on
#     every run only for them to be deleted.
#   - RPMs already in <tree>/Packages are hardlinked, not downloaded.
#   - The rest are downloaded by exact name-version-release.arch.
#   exact: the tree ends up holding exactly that closure; RPMs the list no
#          longer needs (older versions) are dropped. Only for trees no other
#          stage dedupes against.
#   keep:  everything already in the tree stays as well (EPEL: the RPM Fusion and
#          RKE2 stages skip RPMs that EPEL holds, so it must not drop any).
#   The live tree is replaced only once every needed RPM is in the stage. The
#   caller removes <tree>/Packages.staging on exit (trap), and runs createrepo_c.
stage_closure() {
  local tree="$1" mode="$2" dedupe="$3"
  shift 3
  if [[ "$mode" != exact && "$mode" != keep ]] || [[ "${1:-}" != "--" ]]; then
    echo "usage: stage_closure <tree> <exact|keep> \"<dedupe dirs>\" -- <dnf args> -- <specs>" >&2
    return 2
  fi
  shift
  local -a repo_args=() specs=() need=() missing=()
  while [[ $# -gt 0 && "$1" != "--" ]]; do repo_args+=("$1"); shift; done
  [[ $# -gt 0 ]] && shift
  specs=("$@")

  local stage="$tree/Packages.staging" current="$tree/Packages"
  local urls="$stage/.closure-urls" names="" d f url base n_media=0 n_reused=0 n_dropped=0
  local -A in_media=() seen=()
  rm -rf "$stage"
  mkdir -p "$stage" "$current"
  if [[ "$mode" == keep ]]; then
    cp -al "$current/." "$stage/"
  fi

  # 1) Resolve the full closure. --url prints locations and downloads nothing.
  dnf -q download --url --resolve --alldeps "${repo_args[@]}" "${specs[@]}" > "$urls"

  # 2) Index every RPM in the dedupe trees (one find, not one per RPM).
  for d in $dedupe; do
    [[ -d "$d" ]] || continue
    names+="${names:+/}${d##*/}"
    while IFS= read -r f; do in_media[${f##*/}]=1; done < <(find "$d" -name "*.rpm")
  done

  # 3) Sort the closure. The same build can be listed once per repo carrying it.
  while IFS= read -r url; do
    base="${url##*/}"
    [[ "$base" == *.rpm && -z "${seen[$base]:-}" ]] || continue
    seen[$base]=1
    if [[ -n "${in_media[$base]:-}" ]]; then
      n_media=$((n_media + 1))
      continue
    fi
    need+=("$base")
    if [[ -f "$stage/$base" ]]; then
      n_reused=$((n_reused + 1))
    elif [[ -f "$current/$base" ]]; then
      ln "$current/$base" "$stage/$base"
      n_reused=$((n_reused + 1))
    else
      missing+=("${base%.rpm}")
    fi
  done < "$urls"
  rm -f "$urls"
  echo "  ${#seen[@]} RPMs in the closure: $n_media already in ${names:-other trees}," \
       "$n_reused already here, ${#missing[@]} to download"

  # 4) Download only the missing ones, then check nothing needed is absent.
  if [[ ${#missing[@]} -gt 0 ]]; then
    (cd "$stage" && dnf -y download "${repo_args[@]}" "${missing[@]}")
    find "$stage" -mindepth 2 -name "*.rpm" -type f -exec mv -n {} "$stage/" \; 2>/dev/null || true
  fi
  for base in "${need[@]}"; do
    if [[ ! -f "$stage/$base" ]]; then
      echo "ERROR: $base missing after download" >&2
      return 1
    fi
  done

  # keep mode: drop kept RPMs that have since landed in a dedupe tree.
  for f in "$stage"/*.rpm; do
    [[ -f "$f" && -n "${in_media[${f##*/}]:-}" ]] || continue
    rm -f "$f"
    n_dropped=$((n_dropped + 1))
  done
  [[ "$n_dropped" -eq 0 ]] || echo "  dropped $n_dropped RPMs that now ship in ${names}"

  rm -rf "$current"
  mv "$stage" "$current"
}
