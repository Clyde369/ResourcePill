#!/bin/sh
# One signing identity for every build on this Mac, so macOS sees each rebuild as the same app:
# the Keychain stops asking for your password, and microphone permission sticks.
# Self-signed, kept in its own small keychain; nothing is added to your login keychain or trusted system-wide.
# Prints "<keychain path>" when ready; prints nothing if it can't be made (then run.sh signs ad hoc).
set -eu
dir="$HOME/Library/Application Support/ResourcePill/signing"
kc="$dir/signing.keychain-db" pwf="$dir/keychain-password" name="ResourcePill Local Signing"
if [ ! -f "$kc" ]; then
    command -v openssl >/dev/null || exit 0
    mkdir -p "$dir" && chmod 700 "$dir"
    tmp=$(mktemp -d) && trap 'rm -rf "$tmp"' EXIT
    openssl rand -hex 24 > "$pwf" && chmod 600 "$pwf"
    pw=$(cat "$pwf")
    printf '[req]\ndistinguished_name=dn\nx509_extensions=ext\nprompt=no\n[dn]\nCN=%s\n[ext]\nbasicConstraints=critical,CA:false\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=critical,codeSigning\n' "$name" > "$tmp/c.cnf"
    openssl req -x509 -newkey rsa:2048 -nodes -keyout "$tmp/k.pem" -out "$tmp/c.pem" -days 3650 -config "$tmp/c.cnf" 2>/dev/null
    # the older encryption: macOS can't read OpenSSL 3's default
    openssl pkcs12 -export -inkey "$tmp/k.pem" -in "$tmp/c.pem" -out "$tmp/id.p12" -passout "pass:$pw" -name "$name" \
        -certpbe PBE-SHA1-3DES -keypbe PBE-SHA1-3DES -macalg sha1 2>/dev/null
    security create-keychain -p "$pw" "$kc"
    security set-keychain-settings "$kc" # no auto-lock
    security unlock-keychain -p "$pw" "$kc"
    security import "$tmp/id.p12" -k "$kc" -P "$pw" -T /usr/bin/codesign >/dev/null
    security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$pw" "$kc" >/dev/null
fi
security unlock-keychain -p "$(cat "$pwf")" "$kc" 2>/dev/null || exit 0
security find-identity -p codesigning "$kc" | grep -q "\"$name\"" || exit 0
echo "$kc"
