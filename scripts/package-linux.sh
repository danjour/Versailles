#!/bin/bash
# Packages Versailles for Ubuntu 26.04 with GNOME: builds the two programs and puts them, the extension of the shell and the
# Settings window in a .deb. Everything lands in ~/.versailles-build/, outside the repository.
#
# Usage: scripts/package-linux.sh [VERSION]
#
# Needs, besides Swift: libglib2.0-dev libsecret-1-dev libpng-dev libturbojpeg0-dev libpulse-dev libsqlite3-dev libwayland-dev
# libxkbcommon-dev dpkg-dev
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:-$(git describe --tags --abbrev=0 2>/dev/null | sed 's/^v//')}"
VERSION="${VERSION:-0.0.0}"
[[ "$VERSION" =~ ^[0-9][0-9A-Za-z.+~]*$ ]] || { echo "package-linux: '$VERSION' is not a version" >&2; exit 2; }
ARCH="$(dpkg --print-architecture)"
OUT="$HOME/.versailles-build"
STAGE="$OUT/linux/versailles"
LIB="$STAGE/usr/lib/versailles" SHARE="$STAGE/usr/share"

rm -rf "$STAGE"
scripts/stage-linux.sh gnome "$STAGE" "$VERSION"
install -d "$STAGE/DEBIAN"
install -D -m 644 LICENSE "$SHARE/doc/versailles/copyright"
install -m 644 NOTICE "$SHARE/doc/versailles/NOTICE"

# The libraries the two programs are linked to, with the versions they need.
install -d "$OUT/linux/deps/debian"
printf 'Source: versailles\n\nPackage: versailles\nArchitecture: any\n' > "$OUT/linux/deps/debian/control"
LIBRARIES="$(cd "$OUT/linux/deps" && dpkg-shlibdeps -O "$LIB/VersaillesLinuxApp" "$LIB/versailles-linux" | sed -n 's/^shlibs:Depends=//p')"

cat > "$STAGE/DEBIAN/control" <<END
Package: versailles
Version: $VERSION
Architecture: $ARCH
Maintainer: The Versailles Authors <noreply@github.com>
Installed-Size: $(du -sk "$STAGE/usr" | cut -f1)
Depends: $LIBRARIES, gnome-shell (>= 50~), gnome-shell (<< 51~), gjs, gir1.2-gtk-4.0, gir1.2-adw-1, at-spi2-core, espeak-ng, curl, tar, bzip2, unzip, ca-certificates
Recommends: gnome-keyring
Section: utils
Priority: optional
Homepage: https://github.com/graseeel/Versailles
Description: voice assistant that reads the screen and acts on it
 Say or type what you want done, and Versailles does it in the programs you
 already use: it opens, clicks, writes and answers.
 .
 After installing, log out and in again: GNOME turns the extension on then.
END

DEB="$OUT/versailles_${VERSION}_$ARCH.deb"
dpkg-deb --root-owner-group --build "$STAGE" "$DEB" >/dev/null
echo "$DEB"
