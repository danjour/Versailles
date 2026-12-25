#!/bin/bash
# Builds the two programs of Linux and puts them, with everything they need, where a package has its files. For the packages:
# `package-linux.sh` makes the one of Ubuntu, and `PKGBUILD` the one of Arch.
#
# Usage: scripts/stage-linux.sh gnome|hyprland FOLDER VERSION
set -euo pipefail
cd "$(dirname "$0")/.."

[ $# -eq 3 ] && [[ "$1" =~ ^(gnome|hyprland)$ ]] || { echo "usage: stage-linux.sh gnome|hyprland FOLDER VERSION" >&2; exit 2; }
DESKTOP="$1" STAGE="$2" VERSION="$3"
EXTENSION="versailles@versailles.dev"
APP="dev.versailles.Versailles"

# The new build system of Swift 6.4 stops at the planning of this package.
BUILD=(swift build --build-system native -c release --static-swift-stdlib --scratch-path "${VERSAILLES_SCRATCH:-$HOME/.versailles-build/linux/swift}")
for product in VersaillesLinuxApp versailles-linux; do "${BUILD[@]}" --product "$product"; done
BIN="$("${BUILD[@]}" --show-bin-path)"

LIB="$STAGE/usr/lib/versailles" SHARE="$STAGE/usr/share"
install -d "$LIB" "$STAGE/usr/bin"
install -m 755 -s "$BIN/VersaillesLinuxApp" "$BIN/versailles-linux" "$LIB/"
install -m 644 Resources/linux/settings.js Resources/NameSound/versailles.f16 "$LIB/"
printf '%s\n' "$VERSION" > "$LIB/version.txt"
ln -s ../lib/versailles/versailles-linux "$STAGE/usr/bin/versailles-linux"
install -D -m 644 Resources/AppIcon/AppIcon.svg "$SHARE/icons/hicolor/scalable/apps/$APP.svg"
install -D -m 644 "Resources/linux/$APP.desktop" "$SHARE/applications/$APP.desktop"

# What draws over the windows: inside of the shell in GNOME, and a program of its own on Hyprland.
if [ "$DESKTOP" = gnome ]; then
    SHELL_FOLDER="$SHARE/gnome-shell/extensions/$EXTENSION"
    install -d "$SHELL_FOLDER"
    install -m 644 "Resources/linux/$EXTENSION"/* Resources/Cursor/{moving,click,typing}.svg "$SHELL_FOLDER/"
    install -m 644 Resources/AppIcon/AppIcon.svg "$SHELL_FOLDER/versailles.svg"
else
    install -m 644 Resources/linux/overlay.js Resources/Cursor/{moving,click,typing}.svg "$LIB/"
    install -D -m 644 "Resources/linux/$EXTENSION/versailles-symbolic.svg" "$SHARE/icons/hicolor/symbolic/apps/$APP-symbolic.svg"
fi
