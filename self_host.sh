#!/usr/bin/env bash
# Bootstrap: kernel -> p1 (compiler.p interpreted) -> p2 (compiler.p native) -> p3
set -euo pipefail
cd "$(dirname "$0")"
gcc src/p_kernel.c -o p0 -O2
./p0 compile src/compiler.p -o p1
./p1 compile src/compiler.p -o p2
./p2 compile src/compiler.p -o p3
diff p1 p2
diff p2 p3
echo "SELF-HOSTING VERIFIED"
./p1 selftest
sha256sum p1 p2 p3
