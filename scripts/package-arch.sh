#!/bin/bash
# Packages Versailles for Arch with Hyprland, as Omarchy has it, from the last commit of this repository. The package lands in
# ~/.versailles-build/, outside the repository.
#
# Usage: scripts/package-arch.sh [VERSION]
#
# Needs base-devel and Swift (`swift-bin` in the AUR). What else is missing makepkg says, or installs with MAKEPKG_FLAGS=-s.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:-$(git describe --tags --abbrev=0 2>/dev/null | sed 's/^v//; s/-/./g')}"
VERSION="${VERSION:-0.0.0}"
[[ "$VERSION" =~ ^[0-9][0-9A-Za-z.+~]*$ ]] || { echo "package-arch: '$VERSION' is not a version" >&2; exit 2; }
OUT="$HOME/.versailles-build"
WORK="$OUT/arch"

mkdir -p "$WORK"
sed "s/^pkgver=.*/pkgver=$VERSION/" Resources/linux/PKGBUILD > "$WORK/PKGBUILD"
# The name the published one downloads: found here, it is not downloaded.
git archive --format=tar.gz --prefix="Versailles-$VERSION/" -o "$WORK/versailles-$VERSION.tar.gz" HEAD
cd "$WORK"
# shellcheck disable=SC2086
PKGDEST="$OUT" makepkg --force --cleanbuild ${MAKEPKG_FLAGS:-}
