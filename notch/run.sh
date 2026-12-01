#!/bin/sh
# Builds target/ResourcePill.app and opens it. With --no-open it only builds: nothing that runs is touched.
# It has to be a real .app: macOS only lets an app with these usage texts ask for the microphone,
# the Mac's own sound and the music apps.
set -e
cd "$(dirname "$0")"
open=yes
for a in "$@"; do
    case "$a" in
    --no-open) open=no ;;
    *) echo "usage: run.sh [--no-open]" >&2; exit 2 ;;
    esac
done

swift build -c release
helper=
if grep -q '^name = "recorder"' ../mac/Cargo.toml; then
    cargo build --release --manifest-path ../mac/Cargo.toml --bin recorder
    helper=../mac/target/release/recorder
else
    echo "note: ../mac has no \"recorder\" program yet, so this app cannot record. Everything else works." >&2
fi

app=target/ResourcePill.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/ResourcePill" "$app/Contents/MacOS/"
cp Info.plist "$app/Contents/"
[ -d Resources ] && cp -R Resources/. "$app/Contents/Resources/"
if [ -n "$helper" ]; then
    cp "$helper" "$app/Contents/MacOS/recorder"
    codesign --force --sign - --identifier com.resourcepill.mac.recorder "$app/Contents/MacOS/recorder" # inside first
fi
codesign --force --sign - "$app"
codesign --verify --strict "$app"
echo "built $PWD/$app"

if [ "$open" = yes ]; then
    pkill -x ResourcePill && sleep 2 || true
    open "$app"
fi
