#!/bin/sh
# Builds target/ResourcePill.app and opens it. With --no-open it only builds: nothing that runs is touched.
# With --out DIR it builds DIR/ResourcePill.app instead (the app's own updates use this).
# It has to be a real .app: macOS only lets an app with these usage texts ask for the microphone,
# the Mac's own sound and the music apps.
set -e
cd "$(dirname "$0")"
open=yes
out=target
while [ $# -gt 0 ]; do
    case "$1" in
    --no-open) open=no ;;
    --out) [ $# -ge 2 ] || { echo "--out needs a folder" >&2; exit 2; }; out=$2; shift ;;
    *) echo "usage: run.sh [--no-open] [--out DIR]" >&2; exit 2 ;;
    esac
    shift
done

swift build -c release
helper=
if grep -q '^name = "recorder"' ../mac/Cargo.toml; then
    cargo build --release --locked --manifest-path ../mac/Cargo.toml --bin recorder
    helper=../mac/target/release/recorder
else
    echo "note: ../mac has no \"recorder\" program yet, so this app cannot record. Everything else works." >&2
fi

mkdir -p "$out"
app=$out/ResourcePill.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
# the same identity every build when we can make one, so the Keychain and microphone remember the app
kc=$(tools/signing.sh 2>/dev/null || true)
sign() {
    if [ -n "$kc" ]; then codesign --force --keychain "$kc" --sign "ResourcePill Local Signing" "$@"
    else codesign --force --sign - "$@"; fi
}
cp "$(swift build -c release --show-bin-path)/ResourcePill" "$app/Contents/MacOS/"
cp Info.plist "$app/Contents/"
[ -d Resources ] && cp -R Resources/. "$app/Contents/Resources/"
cp ../homelab/setup-ai-user.sh "$app/Contents/Resources/" # the AI terminal set-up, run from the notch
# what this was built from, so the app can follow its branch on GitHub and update itself
src=$(cd .. && pwd -P)
commit=$(git -C "$src" rev-parse HEAD 2>/dev/null || true)
branch=$(git -C "$src" rev-parse --abbrev-ref HEAD 2>/dev/null || true)
subject=$(git -C "$src" log -1 --format=%s 2>/dev/null | tr -d '"\\' | cut -c1-120)
python3 -c 'import json,sys; json.dump(dict(zip(["source","commit","branch","subject"],sys.argv[1:])),open(sys.argv[5],"w"))' \
    "$src" "$commit" "$branch" "$subject" "$app/Contents/Resources/build.json"
if [ -n "$helper" ]; then
    cp "$helper" "$app/Contents/MacOS/recorder"
    sign --identifier com.resourcepill.mac.recorder "$app/Contents/MacOS/recorder" # inside first
fi
sign "$app"
codesign --verify --strict "$app"
case "$app" in /*) echo "built $app" ;; *) echo "built $PWD/$app" ;; esac

if [ "$open" = yes ]; then
    pkill -x ResourcePill && sleep 2 || true
    open "$app"
fi
