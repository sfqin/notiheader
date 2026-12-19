#!/bin/bash
# Compiler is needed only on the publisher Mac, never by the running app.
set -euo pipefail
umask 077
root="$(cd "$(dirname "$0")" && pwd)"
dir="$(/usr/bin/mktemp -d /private/tmp/nh-local-sign-preflight.XXXXXXXX)"
trap '/bin/rm -f "$dir/prepare"; /bin/rmdir "$dir"' EXIT
/usr/bin/clang -std=c11 -D_DARWIN_C_SOURCE -Wall -Wextra -Werror -Wno-deprecated-declarations \
  "$root/prepare-local-signing.c" -framework Security -framework CoreFoundation -o "$dir/prepare"
"$dir/prepare" "$@"
