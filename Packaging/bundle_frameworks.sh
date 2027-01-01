#!/bin/bash
# Bundles libsqlcipher.dylib, its libcrypto dependency, and libzstd.dylib into
# `<app>/Contents/Frameworks/` and rewrites all install names to `@rpath` so the
# packaged app runs cleanly with ZERO Homebrew dependency.
set -euo pipefail

app="${1:?usage: bundle_frameworks.sh <path-to-WeChat Desk.app>}"
fw="$app/Contents/Frameworks"
mkdir -p "$fw"

copy_dylib() {
  local src="$1"
  local name="$2"
  local real
  real=$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$src")
  cp -f "$real" "$fw/$name"
  chmod 0755 "$fw/$name"
  install_name_tool -id "@rpath/$name" "$fw/$name"
}

SQLCIPHER_SRC="${SQLCIPHER_SRC:-/opt/homebrew/lib/libsqlcipher.dylib}"
ZSTD_SRC="${ZSTD_SRC:-/opt/homebrew/lib/libzstd.dylib}"
CRYPTO_SRC="${CRYPTO_SRC:-/opt/homebrew/opt/openssl@4/lib/libcrypto.4.dylib}"

[[ -e "$SQLCIPHER_SRC" ]] || { echo "Missing $SQLCIPHER_SRC" >&2; exit 1; }
[[ -e "$ZSTD_SRC" ]] || { echo "Missing $ZSTD_SRC" >&2; exit 1; }
[[ -e "$CRYPTO_SRC" ]] || { echo "Missing $CRYPTO_SRC" >&2; exit 1; }

copy_dylib "$SQLCIPHER_SRC" "libsqlcipher.dylib"
copy_dylib "$CRYPTO_SRC" "libcrypto.4.dylib"
copy_dylib "$ZSTD_SRC" "libzstd.dylib"

# Rewrite libsqlcipher's absolute Homebrew link to libcrypto -> @rpath/libcrypto.4.dylib
old_crypto=$(otool -L "$fw/libsqlcipher.dylib" | awk '/libcrypto/ {print $1; exit}')
if [[ -n "$old_crypto" && "$old_crypto" != "@rpath/libcrypto.4.dylib" ]]; then
  install_name_tool -change "$old_crypto" "@rpath/libcrypto.4.dylib" "$fw/libsqlcipher.dylib"
fi

# Verify zero /opt/homebrew or /usr/local leaks remain in embedded frameworks
for lib in "$fw"/*.dylib; do
  if otool -L "$lib" | grep -qE '/opt/homebrew|/usr/local'; then
    echo "ERROR: non-relocatable dependency in $lib:" >&2
    otool -L "$lib" >&2
    exit 1
  fi
  codesign --force --sign - "$lib"
done

# Ensure main executable has @executable_path/../Frameworks rpath
exe="$app/Contents/MacOS/WeChatDesk"
if [[ -f "$exe" ]]; then
  if ! otool -l "$exe" | grep -q '@executable_path/../Frameworks'; then
    install_name_tool -add_rpath '@executable_path/../Frameworks' "$exe"
  fi
fi

echo "BUNDLED_FRAMEWORKS_OK: $(ls -1 "$fw" | tr '\n' ' ')"
