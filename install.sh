#!/usr/bin/env bash
set -euo pipefail

die() { printf 'facet install: %s\n' "$*" >&2; exit 1; }

install_facet() (
  local platform version releases prefix bin_dir archive url checksum actual workspace destination lock
  case "$(uname -s):$(uname -m)" in
    Darwin:arm64) platform=arm64-darwin ;;
    Linux:x86_64) platform=x86_64-linux ;;
    Linux:aarch64|Linux:arm64) platform=aarch64-linux ;;
    *) die "unsupported platform $(uname -s) $(uname -m)" ;;
  esac

  [[ $# -le 1 ]] || die "usage: install.sh [VERSION]"
  releases=https://github.com/gosukiwi/facet.rb/releases
  version=${1:-}
  if [[ -z "$version" ]]; then
    url=$(curl -fsSL -o /dev/null -w '%{url_effective}' "$releases/latest")
    [[ "$url" == "$releases/tag/v"* ]] || die "no stable Facet release found"
    version=${url##*/v}
  fi
  [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "expected a version such as 0.1.0"

  prefix=${FACET_INSTALL_DIR:-"${XDG_DATA_HOME:-"$HOME/.local/share"}/facet"}
  bin_dir=${FACET_BIN_DIR:-"$HOME/.local/bin"}
  [[ "$prefix" == /* && "$bin_dir" == /* ]] || die "install paths must be absolute"
  if [[ -e "$bin_dir/facet" || -L "$bin_dir/facet" ]]; then
    [[ -L "$bin_dir/facet" ]] || die "$bin_dir/facet already exists"
    case "$(readlink "$bin_dir/facet")" in
      "$prefix"/facet-*/bin/facet) ;;
      *) die "$bin_dir/facet points to another installation" ;;
    esac
  fi

  archive="facet-$version-$platform.tar.gz"
  url="$releases/download/v$version/$archive"
  mkdir -p "$prefix" "$bin_dir"
  workspace=$(mktemp -d "$prefix/.install.XXXXXXXX")
  trap 'rm -rf "$workspace"' EXIT
  lock="$prefix/.install-lock"
  mkdir "$lock" 2>/dev/null || die "another Facet install is using $prefix"
  trap 'rm -rf "$workspace"; rmdir "$lock"' EXIT
  curl -fsSL "$url.sha256" -o "$workspace/checksum"
  checksum=$(cat "$workspace/checksum")
  [[ "$checksum" =~ ^[0-9a-f]{64}$ ]] || die "invalid release checksum"
  curl -fsSL "$url" -o "$workspace/$archive"
  if command -v sha256sum >/dev/null 2>&1; then
    actual=$(sha256sum "$workspace/$archive")
  else
    actual=$(shasum -a 256 "$workspace/$archive")
  fi
  [[ "${actual%% *}" == "$checksum" ]] || die "archive checksum mismatch"

  tar -xzf "$workspace/$archive" -C "$workspace"
  destination="$prefix/${archive%.tar.gz}"
  "$workspace/${archive%.tar.gz}/bin/facet" --help >/dev/null
  if [[ -e "$destination" || -L "$destination" ]]; then
    [[ -d "$destination" && ! -L "$destination" ]] || die "$destination already exists"
    cmp -s "$workspace/checksum" "$destination/.archive.sha256" ||
      die "$destination was installed from a different archive"
  else
    cp "$workspace/checksum" "$workspace/${archive%.tar.gz}/.archive.sha256"
    mv "$workspace/${archive%.tar.gz}" "$destination"
  fi
  "$destination/bin/facet" --help >/dev/null
  ln -sfn "$destination/bin/facet" "$bin_dir/facet"
  printf 'Installed Facet %s at %s/facet\n' "$version" "$bin_dir"
  case ":$PATH:" in
    *":$bin_dir:"*) ;;
    *) printf 'Add %s to your PATH to run facet.\n' "$bin_dir" ;;
  esac
)

install_facet "$@"
