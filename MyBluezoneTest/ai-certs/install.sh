#!/bin/sh
# ─────────────────────────────────────────────────────────────────────────────
# ai-certs/install.sh — run at IMAGE BUILD time by Dockerfile.ai-sandbox and
# Dockerfile.ai-sandbox-android. Adds every certificate in the *.crt / *.pem
# files copied to /tmp/ai-certs to the image's trust stores:
#
#   • the system bundle (/etc/ssl/certs/ca-certificates.crt) — git, curl,
#     OpenSSL; the Dockerfiles point NODE_EXTRA_CA_CERTS at it for Claude
#     Code, npm and Metro (Node does not read the system store on its own)
#   • the JDK's cacerts, when the image has a JDK — Gradle, sdkmanager
#
# No certificate files: does nothing, so images build the same as before.
# A file with a private key in it fails the build: it would end up in the image.
# ─────────────────────────────────────────────────────────────────────────────
set -eu

SRC=/tmp/ai-certs
DST=/usr/local/share/ca-certificates/blue-zone

rm -rf "$DST"   # start clean, so a re-run reflects only the files given now
mkdir -p "$DST"
for f in "$SRC"/*.crt "$SRC"/*.pem; do
  [ -f "$f" ] || continue
  if grep -q 'PRIVATE KEY' "$f"; then
    echo "ai-certs: $(basename "$f") contains a PRIVATE KEY — certificates only." >&2
    exit 1
  fi
  # One certificate per .crt file: update-ca-certificates and keytool only
  # read the first certificate of a file, and exported bundles often hold a
  # root plus intermediates. Anything outside BEGIN/END blocks is dropped.
  name="$(basename "$f")"; name="${name%.*}"
  awk -v p="$DST/$name" '
    /-----BEGIN CERTIFICATE-----/ { n++; out = sprintf("%s-%d.crt", p, n) }
    out { print > out }
    /-----END CERTIFICATE-----/ { close(out); out = "" }
  ' "$f"
done

count="$(find "$DST" -name '*.crt' | wc -l | tr -d ' ')"
if [ "$count" -eq 0 ]; then
  rmdir "$DST"
  echo "ai-certs: no extra CA certificates."
  exit 0
fi

update-ca-certificates >/dev/null 2>&1 || {
  echo "ai-certs: update-ca-certificates failed." >&2
  exit 1
}

for c in "$DST"/*.crt; do
  grep -qF "$(sed -n '2p' "$c")" /etc/ssl/certs/ca-certificates.crt || {
    echo "ai-certs: $(basename "$c") did not reach the system bundle." >&2
    exit 1
  }
done

if [ -n "${JAVA_HOME:-}" ] && command -v keytool >/dev/null 2>&1; then
  for c in "$DST"/*.crt; do
    alias="blue-zone-$(basename "$c" .crt)"
    keytool -delete -cacerts -storepass changeit -alias "$alias" >/dev/null 2>&1 || true
    keytool -importcert -noprompt -cacerts -storepass changeit \
      -alias "$alias" -file "$c" >/dev/null
  done
  echo "ai-certs: added $count certificate(s) to the system bundle and the JDK."
else
  echo "ai-certs: added $count certificate(s) to the system bundle."
fi
