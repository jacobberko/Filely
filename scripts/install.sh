#!/bin/bash
# Build from this checkout and install for the current macOS user.
set -euo pipefail

if [[ $# -gt 1 || ( $# -eq 1 && $1 != --no-open ) ]]; then
    printf 'Usage: ./scripts/install.sh [--no-open]\n' >&2
    exit 64
fi
if [[ "$(uname -s)" != Darwin ]]; then
    printf 'Filely requires macOS 26 or later.\n' >&2
    exit 1
fi
version="$(/usr/bin/sw_vers -productVersion)"
if (( ${version%%.*} < 26 )); then
    printf 'Filely requires macOS 26 or later. This Mac runs %s.\n' "$version" >&2
    exit 1
fi
if [[ $EUID == 0 || ${HOME:-} != /* || "$HOME" == / ]]; then
    printf 'Run this installer as your regular macOS account.\n' >&2
    exit 1
fi

applications="$HOME/Applications"
destination="$applications/Filely.app"
if [[ -e "$destination" || -L "$destination" ]]; then
    printf 'An item already exists at %s. Leaving it untouched.\n' "$destination" >&2
    exit 1
fi
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
if ! /usr/bin/xcodebuild -version >/dev/null 2>&1 ||
   ! sdk="$(/usr/bin/xcrun --sdk macosx --show-sdk-version 2>/dev/null)" ||
   (( ${sdk%%.*} < 26 )); then
    printf 'Install Xcode with the macOS 26 SDK or later and open Xcode once to finish setup.\n' >&2
    exit 1
fi

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
./scripts/build.sh release
mkdir -p "$applications"
stage="$(mktemp -d "$applications/.filely-install.XXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
app="$stage/Filely.app"
/usr/bin/ditto build/Filely.app "$app"
# File Provider can add metadata to local builds in synced project folders.
# Only clean our staging copy. Preserve the system's quarantine settings.
/usr/bin/xattr -dr com.apple.FinderInfo "$app" 2>/dev/null || true
/usr/bin/xattr -dr com.apple.ResourceFork "$app" 2>/dev/null || true
/usr/bin/codesign --verify --strict "$app"

# Move into the parent directory, refusing any Filely.app that appeared mid-build.
/bin/mv -n "$app" "$applications/"
if [[ -e "$app" ]]; then
    printf 'Another Filely.app appeared during installation. Leaving it untouched.\n' >&2
    exit 1
fi
printf 'Installed %s\n' "$destination"
if [[ ${1:-} != --no-open ]]; then
    /usr/bin/open "$destination"
fi
