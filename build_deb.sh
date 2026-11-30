#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
gcc src/gen.c -o gen -O2
rm -rf lib pkg
./gen
./self_host.sh
./check_libs.sh
# ship a static compiler so it does not depend on the build machine's glibc
./p1 compile --static src/compiler.p -o p-static
./p-static compile --static src/compiler.p -o p-static2
cmp p-static p-static2 && echo "STATIC SELF-HOSTING VERIFIED"
mkdir -p pkg/DEBIAN pkg/usr/bin pkg/usr/lib/p-lang/lib pkg/usr/lib/p-lang/src pkg/usr/share/doc/p-language
cp p-static pkg/usr/bin/p
cp src/* pkg/usr/lib/p-lang/src/
cp lib/*.p pkg/usr/lib/p-lang/lib/
cp README.md pkg/usr/share/doc/p-language/
echo "Package: p-language
Version: 0.10.1
Architecture: amd64
Depends: gcc, libc6-dev
Recommends: curl, openssl, libsqlite3-dev
Maintainer: P Team
Description: P 0.10.1 Native — Self-hosted, 100 libs, no python." > pkg/DEBIAN/control
chmod -R u=rwX,go=rX pkg
dpkg-deb --root-owner-group --build pkg p-language_0.10.1_amd64.deb
