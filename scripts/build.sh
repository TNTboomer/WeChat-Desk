#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/cache dist
work=$(mktemp -d "$PWD/.build/build.XXXXXX")
trap 'rm -rf "$work"' EXIT
app="$work/WeChat Desk.app"
arch=$(uname -m)
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks" "$work/Desk.iconset"
plutil -lint Resources/Info.plist
cp Resources/Info.plist "$app/Contents/"
cp Resources/ArchiveView.html \
   scripts/snapshot.py scripts/source_registry.py scripts/keystore.py \
   scripts/sqlcipher_bridge.py scripts/lldb_capture_pid.py scripts/key_setup.py \
   scripts/msg_parser.py scripts/chat_reader.py scripts/client_tools.py \
   scripts/report_engine.py scripts/backup_merger.py scripts/mcp_server.py \
   scripts/desk_cli.py Sockets/PIIMCP/mcp2_server.py Sockets/CloneKit/persistent_signer.py \
   LICENSE THIRD_PARTY_LICENSE "$app/Contents/Resources/"

swift_files=()
while IFS= read -r line; do
  swift_files+=("$line")
done < <(find Sources -name '*.swift' | sort)

xcrun swiftc -swift-version 5 -target "$arch-apple-macos13.0" -module-cache-path "$PWD/.build/cache" \
  -O "${swift_files[@]}" -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
  -o "$app/Contents/MacOS/WeChatDesk"

xcrun swift -module-cache-path "$PWD/.build/cache" scripts/Icon.swift "$work/Desk.iconset" "$app/Contents/Resources/Desk.icns"

# Embed libsqlcipher, libcrypto, and libzstd with @rpath rewriting (zero Homebrew runtime dependency)
if [[ -f "Packaging/bundle_frameworks.sh" ]]; then
  chmod +x Packaging/bundle_frameworks.sh
  ./Packaging/bundle_frameworks.sh "$app"
fi

/usr/bin/codesign --force --sign - "$app"
/usr/bin/codesign --verify --strict "$app"
name="WeChat-Desk-macOS-$arch.zip"
ditto -c -k --keepParent --norsrc "$app" "$work/$name"
if [[ -e "dist/WeChat Desk.app" ]]; then
  mv "dist/WeChat Desk.app" "$work/previous.app"
fi
mv "$app" dist/
mv "$work/$name" dist/
echo "$PWD/dist/WeChat Desk.app"
