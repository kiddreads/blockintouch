#!/bin/bash
# Checks Blockintouch's own code signer (InApp/Signing/MachOSigner.swift) on an arm64 Mac, against
# codesign, openssl and the kernel (CI: .github/workflows/bedrock-guest.yml). macOS 15 or later.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
INAPP="$ROOT/Sources/Blockintouch/Engines/Bedrock/InApp"
V="$INAPP/Vendor"
BASE="${1:-$(mktemp -d)}"
mkdir -p "$BASE"
OUT="$(mktemp -d "$BASE/run.XXXXXX")"
echo "working in $OUT"

failures=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; [ -z "${2:-}" ] || printf '%s\n' "$2" | sed 's/^/     /'; failures=$((failures + 1)); }
# check "what" command...: passes when the command succeeds.
check() {
  local what="$1" output
  shift
  if output="$("$@" 2>&1)"; then ok "$what"; else bad "$what" "$output"; fi
}
# status "what" expected command...: passes when the command exits with that status.
status() {
  local what="$1" expected="$2" output code=0
  shift 2
  output="$("$@" 2>&1)" || code=$?
  if [ "$code" = "$expected" ]; then ok "$what"; else bad "$what (exit $code, not $expected)" "$output"; fi
}
# has "what" "text" command...: passes when the command's output has that text.
has() {
  local what="$1" text="$2" output
  shift 2
  output="$("$@" 2>&1)" || true
  if grep -qF -- "$text" <<<"$output"; then ok "$what"; else bad "$what (no \"$text\")" "$output"; fi
}
lacks() {
  local what="$1" text="$2" output
  shift 2
  output="$("$@" 2>&1)" || true
  if grep -qF -- "$text" <<<"$output"; then bad "$what (has \"$text\")" "$output"; else ok "$what"; fi
}

echo "== build"
swiftc -O -o "$OUT/harness" "$INAPP/Signing/MachOSigner.swift" "$HERE/main.swift"
H="$OUT/harness"
cat > "$OUT/library.c" <<'EOF'
static const char *words[] = {"a", "library"};   /* some fixed-up data */
int answer(void) { return words[1][0] == 'l' ? 7 : 1; }
EOF
cat > "$OUT/program.c" <<'EOF'
#include <stdio.h>
int main(void) { puts("program ran"); return 42; }
EOF
clang -arch arm64 -dynamiclib -O1 -o "$OUT/library.dylib" "$OUT/library.c"
clang -arch arm64 -O1 -o "$OUT/program" "$OUT/program.c"
clang -arch arm64 -arch arm64e -arch x86_64 -dynamiclib -O1 -o "$OUT/universal.dylib" "$OUT/library.c"

echo "== library, ad-hoc"
cp "$OUT/library.dylib" "$OUT/a.dylib"
check "sign over the linker's signature" "$H" sign-file "$OUT/a.dylib"
check "codesign --verify --strict" codesign -v --strict "$OUT/a.dylib"
has "CodeDirectory version 0x20400" "CodeDirectory v=20400" codesign -dvvv "$OUT/a.dylib"
has "SHA-1 and SHA-256 directories" "Hash choices=sha1,sha256" codesign -dvvv "$OUT/a.dylib"
has "flagged ad-hoc" "flags=0x2(adhoc)" codesign -dvvv "$OUT/a.dylib"
status "dlopen and call it" 7 "$H" dlopen "$OUT/a.dylib" answer
check "sign it again" "$H" sign-file "$OUT/a.dylib"
check "still valid" codesign -v --strict "$OUT/a.dylib"

cp "$OUT/library.dylib" "$OUT/b.dylib"
codesign --remove-signature "$OUT/b.dylib"
lacks "signature removed" "LC_CODE_SIGNATURE" otool -l "$OUT/b.dylib"
check "add a signature where there was none" "$H" sign-file "$OUT/b.dylib"
check "codesign --verify --strict" codesign -v --strict "$OUT/b.dylib"
status "dlopen and call it" 7 "$H" dlopen "$OUT/b.dylib" answer

echo "== universal library (arm64, arm64e, x86_64)"
cp "$OUT/universal.dylib" "$OUT/u.dylib"
check "sign" "$H" sign-file "$OUT/u.dylib"
for arch in arm64 arm64e x86_64; do
  check "$arch slice verifies" codesign -v --strict --arch "$arch" "$OUT/u.dylib"
  has "$arch slice has both directories" "Hash choices=sha1,sha256" codesign -dvvv --arch "$arch" "$OUT/u.dylib"
done
check "still a universal file" lipo "$OUT/u.dylib" -verify_arch arm64 arm64e x86_64
status "dlopen and call it" 7 "$H" dlopen "$OUT/u.dylib" answer

echo "== program, ad-hoc"
cp "$OUT/program" "$OUT/unsigned"
codesign --remove-signature "$OUT/unsigned"
# Some CI Macs run with code-signing enforcement relaxed: then this only informs, and the
# codesign --verify checks below carry the proof.
set +e; bash -c '"$1"; exit $?' _ "$OUT/unsigned" >/dev/null 2>&1; code=$?; set -e
echo "info unsigned program exit $code ($( [ $code = 137 ] && echo "killed: the kernel enforces signatures" || echo "not killed: enforcement relaxed on this Mac"))"
check "sign the unsigned program" "$H" sign-file "$OUT/unsigned"
status "it runs" 42 "$OUT/unsigned"
cp "$OUT/program" "$OUT/linked"
check "sign over the linker's signature" "$H" sign-file "$OUT/linked"
check "codesign --verify --strict" codesign -v --strict "$OUT/linked"
status "it runs" 42 "$OUT/linked"
has "identifier is the file name" "Identifier=linked" codesign -dvvv "$OUT/linked"

echo "== entitlements (XML and DER)"
cat > "$OUT/entitlements.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>get-task-allow</key><true/>
<key>application-identifier</key><string>TESTTEAM01.example.app</string>
<key>com.apple.developer.team-identifier</key><string>TESTTEAM01</string>
<key>keychain-access-groups</key><array><string>TESTTEAM01.*</string><string>other</string></array>
<key>Z-number</key><integer>300</integer><key>negative</key><integer>-129</integer>
<key>off</key><false/><key>empty</key><string></string>
<key>nested</key><dict><key>b</key><true/><key>a</key><string>é long enough to need two length bytes: 0123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789</string></dict>
</dict></plist>
EOF
cp "$OUT/program" "$OUT/entitled"; cp "$OUT/program" "$OUT/reference"
check "sign with entitlements" "$H" sign-file --entitlements "$OUT/entitlements.plist" "$OUT/entitled"
codesign -f -s - --entitlements "$OUT/entitlements.plist" "$OUT/reference" 2>/dev/null
check "codesign --verify --strict" codesign -v --strict "$OUT/entitled"
mkdir "$OUT/ours" "$OUT/theirs"
"$H" dump "$OUT/entitled" "$OUT/ours"
"$H" dump "$OUT/reference" "$OUT/theirs"
check "DER entitlements are byte for byte codesign's" cmp "$OUT/ours/0-slot7" "$OUT/theirs/0-slot7"
has "XML entitlements read back" "TESTTEAM01.example.app" codesign -d --entitlements - --xml "$OUT/entitled"
has "seven special slots" "+7" codesign -dvvv "$OUT/entitled"

echo "== app bundle, ad-hoc"
APP="$OUT/Test.app"
mkdir -p "$APP/Frameworks/Nested.framework" "$APP/en.lproj" "$APP/Base.lproj" "$APP/data"
plist() {
  printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>CFBundleExecutable</key><string>%s</string><key>CFBundleIdentifier</key><string>example.%s</string></dict></plist>\n' "$1" "$1"
}
plist Test > "$APP/Info.plist"
plist Nested > "$APP/Frameworks/Nested.framework/Info.plist"
cp "$OUT/program" "$APP/Test"
cp "$OUT/library.dylib" "$APP/Frameworks/x.dylib"
cp "$OUT/library.dylib" "$APP/Frameworks/Nested.framework/Nested"
echo "a resource" > "$APP/data/resource.txt"
echo "hidden" > "$APP/data/.hidden"
echo "junk" > "$APP/data/.DS_Store"
echo '"a" = "b";' > "$APP/en.lproj/a.strings"
echo "v" > "$APP/en.lproj/locversion.plist"
echo "b" > "$APP/Base.lproj/b.txt"
echo "APPL????" > "$APP/PkgInfo"
ln -s data/resource.txt "$APP/link"
cp -R "$APP" "$OUT/Reference.app"

check "sign the bundle" "$H" sign-bundle "$APP"
check "codesign --verify --deep --strict" codesign -v --deep --strict "$APP"
has "identifier from Info.plist" "Identifier=example.Test" codesign -dvvv "$APP"
has "three special slots" "+3" codesign -dvvv "$APP"
lacks "Info.plist bound" "Info.plist=not bound" codesign -dvvv "$APP"
has "resources sealed" "Sealed Resources version=2" codesign -dvvv "$APP"
for nested in Frameworks/x.dylib Frameworks/Nested.framework; do
  check "$nested verifies" codesign -v --strict "$APP/$nested"
done
status "the program runs" 42 "$APP/Test"
status "dlopen the library" 7 "$H" dlopen "$APP/Frameworks/x.dylib" answer
status "dlopen the framework" 7 "$H" dlopen "$APP/Frameworks/Nested.framework/Nested" answer

# The same files must be sealed (same optional marks and links) as when codesign signs this
# bundle; codesign --verify above has already checked our hashes.
codesign -f -s - "$OUT/Reference.app/Frameworks/x.dylib" 2>/dev/null
codesign -f -s - "$OUT/Reference.app/Frameworks/Nested.framework" 2>/dev/null
codesign -f -s - "$OUT/Reference.app" 2>/dev/null
sealed() { # names, and whether optional or a link, of CodeResources' two lists
  local list
  for list in files files2; do
    plutil -extract "$list" json -o - "$1/_CodeSignature/CodeResources" |
      python3 -I -c 'import json, sys
for k, v in sorted(json.load(sys.stdin, strict=False).items()):
    d = v if isinstance(v, dict) else {}
    print(sys.argv[1], k, "optional" if d.get("optional") else "", d.get("symlink", ""))' "$list"
  done
}
# plutil can't turn data into JSON: blank the hashes first (codesign --verify has checked them).
names() {
  local copy="$OUT/names-$2/_CodeSignature"
  mkdir -p "$copy"
  sed -e '/<data>/,/<\/data>/c\
<string></string>' "$1/_CodeSignature/CodeResources" > "$copy/CodeResources"
  sealed "$OUT/names-$2"
}
names "$APP" ours > "$OUT/sealed-ours"
names "$OUT/Reference.app" theirs > "$OUT/sealed-theirs"
check "the sealed file list is codesign's" diff "$OUT/sealed-theirs" "$OUT/sealed-ours"

cp -R "$APP" "$OUT/Tampered.app"
echo "changed" >> "$OUT/Tampered.app/data/resource.txt"
status "a changed resource breaks the seal" 1 codesign -v --strict "$OUT/Tampered.app"

echo "== Minecraft's path: patched into a library, signed, loaded, main() called"
clang -arch arm64 -O1 -o "$OUT/guest" "$ROOT/tools/bedrock-guest-test/guest.c"
clang -arch arm64 -fobjc-arc -fmodules -I"$V/LiveContainer" -I"$V/litehook" \
  -o "$OUT/guest-harness" "$ROOT/tools/bedrock-guest-test/harness.m" "$V/LiveContainer/LCMachOUtils.m" \
  "$V/LiveContainer/utils.m" "$V/litehook/litehook.c" -framework Foundation
check "patch" "$OUT/guest-harness" "$OUT/guest"
check "sign" "$H" sign-file "$OUT/guest"
check "codesign --verify --strict" codesign -v --strict "$OUT/guest"
check "load and run" "$OUT/guest-harness" "$OUT/guest" --load

echo "== with a certificate (self-signed, so structure and cryptography only: no trust)"
# certificate <name> <extra subject line>: a throwaway RSA-2048 code signing identity, name.p12.
certificate() {
  cat > "$OUT/$1.cnf" <<EOF
[req]
distinguished_name = name
x509_extensions = usage
prompt = no
[name]
CN = Signer Test: $1
$2
O = Example
[usage]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 2 -config "$OUT/$1.cnf" \
    -keyout "$OUT/$1.key" -out "$OUT/$1.pem" 2>/dev/null
  /usr/bin/openssl pkcs12 -export -inkey "$OUT/$1.key" -in "$OUT/$1.pem" -passout pass:test -out "$OUT/$1.p12"
  /usr/bin/openssl x509 -in "$OUT/$1.pem" -outform DER -out "$OUT/$1.der"
}
certificate team "OU = TESTTEAM01"
certificate plain ""

cp "$OUT/library.dylib" "$OUT/s.dylib"
check "sign with the identity" "$H" sign-file --p12 "$OUT/team.p12" --identifier example.signed "$OUT/s.dylib"
has "authority is the certificate" "Authority=Signer Test: team" codesign -dvvv "$OUT/s.dylib"
has "team from the certificate's OU" "TeamIdentifier=TESTTEAM01" codesign -dvvv "$OUT/s.dylib"
has "identifier as given" "Identifier=example.signed" codesign -dvvv "$OUT/s.dylib"
has "signing time" "Signed Time=" codesign -dvvv "$OUT/s.dylib"
lacks "not ad-hoc" "adhoc" codesign -dvvv "$OUT/s.dylib"

mkdir "$OUT/extracted" "$OUT/signed"
(cd "$OUT/extracted" && codesign -d --extract-certificates "$OUT/s.dylib" 2>/dev/null)
check "embedded leaf is the certificate" cmp "$OUT/extracted/codesign0" "$OUT/team.der"
"$H" dump "$OUT/s.dylib" "$OUT/signed"
# Verifies the RSA signature over the signed attributes and their messageDigest against the
# SHA-1 CodeDirectory (-noverify: the certificate isn't trusted).
check "openssl verifies the CMS" /usr/bin/openssl smime -verify -inform DER -noverify -binary \
  -in "$OUT/signed/0-slot10000" -content "$OUT/signed/0-slot0" -out /dev/null
status "openssl rejects other content" 4 /usr/bin/openssl smime -verify -inform DER -noverify -binary \
  -in "$OUT/signed/0-slot10000" -content "$OUT/signed/0-slot1000" -out /dev/null
has "Apple's intermediate travels with it" "OU=G3" /usr/bin/openssl pkcs7 -inform DER -print_certs -noout -text -in "$OUT/signed/0-slot10000"
cdhash() { /usr/bin/openssl dgst "-$1" -binary "$2" | head -c 20 | xxd -p -c 40; }
has "codesign's CDHash is the SHA-256 directory's" "CDHash=$(cdhash sha256 "$OUT/signed/0-slot1000")" \
  codesign -dvvv "$OUT/s.dylib"
/usr/bin/openssl asn1parse -inform DER -in "$OUT/signed/0-slot10000" > "$OUT/cms.txt"
has "CDHashes attribute" "1.2.840.113635.100.9.1" cat "$OUT/cms.txt"
has "CDHashes2 attribute" "1.2.840.113635.100.9.2" cat "$OUT/cms.txt"
# codesign stops only at trust when everything else about the signature is right.
verdict="$(codesign -v --strict "$OUT/s.dylib" 2>&1)" && verdict="valid" || true
case "$verdict" in
  valid|*CSSMERR_TP_NOT_TRUSTED*) ok "codesign --verify finds nothing wrong but trust" ;;
  *) bad "codesign --verify finds nothing wrong but trust" "$verdict" ;;
esac
# The macOS kernel accepts a self-signed certificate, but not a team identifier it can't trace to
# Apple, so loading is checked with a certificate that has no team (no OU).
cp "$OUT/universal.dylib" "$OUT/p.dylib"
check "sign a universal library with a certificate without a team" "$H" sign-file --p12 "$OUT/plain.p12" "$OUT/p.dylib"
for arch in arm64 arm64e x86_64; do
  check "$arch slice verifies" codesign -v --strict --arch "$arch" "$OUT/p.dylib"
done
has "no team" "TeamIdentifier=not set" codesign -dvvv "$OUT/p.dylib"
status "the kernel loads it (page hashes and CMS accepted)" 7 "$H" dlopen "$OUT/p.dylib" answer
cp "$OUT/program" "$OUT/p"
check "sign a program the same way" "$H" sign-file --p12 "$OUT/plain.p12" "$OUT/p"
status "it runs" 42 "$OUT/p"

cp -R "$OUT/Reference.app" "$OUT/Signed.app"
check "sign a bundle with the identity" "$H" sign-bundle --p12 "$OUT/team.p12" --identifier example.host "$OUT/Signed.app"
for nested in "" /Frameworks/x.dylib /Frameworks/Nested.framework; do
  has "Signed.app$nested has the team" "TeamIdentifier=TESTTEAM01" codesign -dvvv "$OUT/Signed.app$nested"
  has "Signed.app$nested has the identifier" "Identifier=example.host" codesign -dvvv "$OUT/Signed.app$nested"
done

if [ "$failures" -ne 0 ]; then
  echo "$failures check(s) failed"
  exit 1
fi
echo "all checks passed"
