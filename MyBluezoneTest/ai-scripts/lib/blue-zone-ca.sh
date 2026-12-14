#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# lib/blue-zone-ca.sh — trust an extra root CA in the INTERACTIVE session, for
# networks that inspect HTTPS (Zscaler, Netskope, a corporate proxy, ...).
# Off unless BLUE_ZONE_EXTRA_CA_FILE names a PEM file.
#
#   blue_zone_ca_enabled   is an extra CA configured for this run?
#   blue_zone_ca_check     the file exists and holds certificates only — fails CLOSED
#   blue_zone_ca_write     generate the trust files + compose overlay
#
# Without it, every TLS connection from the session fails with
# SELF_SIGNED_CERT_IN_CHAIN: the inspecting proxy re-signs traffic with the
# company's root, which the Mac trusts (keychain) but the containers do not.
#
# What gets the CA (all generated on the host, mounted READ-ONLY at
# /etc/blue-zone-ca, so the session cannot change what it trusts):
#   • Node — Claude Code itself, npm, Metro:  NODE_EXTRA_CA_CERTS
#   • git, curl, OpenSSL tools:               the image's own bundle + the CA
#                                             (SSL_CERT_FILE, CURL_CA_BUNDLE,
#                                             GIT_SSL_CAINFO)
#   • Gradle, when Android is on:             the JDK's cacerts + the CA, as a
#                                             PKCS12 trust store named in the
#                                             generated gradle.properties
#
# Sourced, not executed. Requires blue-zone.config.sh to be sourced first.
# ─────────────────────────────────────────────────────────────────────────────

: "${BOLD:=}" "${GREEN:=}" "${YELLOW:=}" "${RED:=}" "${CYAN:=}" "${RESET:=}"

: "${BLUE_ZONE_EXTRA_CA_FILE:=}"
: "${BLUE_ZONE_CA_COMPOSE_FILE:=docker-compose.ca.yml}"
: "${BLUE_ZONE_CA_DIR:=${BLUE_ZONE_ROOT:-/tmp/blue-zone/project}/.ca-sandbox}"

# Where the trust files appear inside the session container.
BLUE_ZONE_CA_MOUNT=/etc/blue-zone-ca
BLUE_ZONE_CA_JAVA_STORE="$BLUE_ZONE_CA_MOUNT/java-truststore.p12"
BLUE_ZONE_CA_JAVA_PASS=changeit

blue_zone_ca_enabled() {
  [ -n "${BLUE_ZONE_EXTRA_CA_FILE:-}" ]
}

# ─────────────────────────────────────────────────────────────────────────────
# blue_zone_ca_check — 0 when the file is safe to hand to the session.
# ─────────────────────────────────────────────────────────────────────────────
blue_zone_ca_check() {
  local f="$BLUE_ZONE_EXTRA_CA_FILE"
  if [ ! -f "$f" ] || [ ! -r "$f" ]; then
    echo -e "  ${RED}VIOLATION${RESET} - BLUE_ZONE_EXTRA_CA_FILE '$f' is not a readable file."
    return 1
  fi
  # It is mounted into the sandbox: a private key in it would leak to the session.
  if grep -q 'PRIVATE KEY' "$f"; then
    echo -e "  ${RED}VIOLATION${RESET} - BLUE_ZONE_EXTRA_CA_FILE contains a PRIVATE KEY. Give it the"
    echo    "              certificate(s) only."
    return 1
  fi
  if ! grep -q -- '-----BEGIN CERTIFICATE-----' "$f"; then
    echo -e "  ${RED}VIOLATION${RESET} - BLUE_ZONE_EXTRA_CA_FILE has no PEM certificate"
    echo    "              (-----BEGIN CERTIFICATE-----). Export it as PEM / Base-64."
    return 1
  fi
  return 0
}

# Number of certificates in the configured file.
blue_zone_ca_count() {
  grep -c -- '-----BEGIN CERTIFICATE-----' "$BLUE_ZONE_EXTRA_CA_FILE"
}

# ─────────────────────────────────────────────────────────────────────────────
# blue_zone_ca_write <project_root> <with_java:0|1> — generate the trust files
# in $BLUE_ZONE_CA_DIR from the image the session runs (claude-cli, under the
# current COMPOSE_FILE) and write the compose overlay. Returns 1 on failure.
# ─────────────────────────────────────────────────────────────────────────────
blue_zone_ca_write() {
  local project_root="$1" with_java="${2:-0}" dir="$BLUE_ZONE_CA_DIR" tmp
  blue_zone_ca_check >/dev/null || return 1
  mkdir -p "$dir"
  # Only certificate blocks, so nothing else in the file reaches the session.
  sed -n '/-----BEGIN CERTIFICATE-----/,/-----END CERTIFICATE-----/p' \
    "$BLUE_ZONE_EXTRA_CA_FILE" > "$dir/extra-ca.pem"

  # The image's own CA bundle + ours. Read from the image rather than the host:
  # it is the bundle git and curl in the container would otherwise use.
  tmp="$dir/ca-bundle.pem.tmp"
  if ! docker compose run --rm --no-deps -T --entrypoint cat claude-cli \
        /etc/ssl/certs/ca-certificates.crt > "$tmp" 2>/dev/null \
     || ! grep -q -- '-----BEGIN CERTIFICATE-----' "$tmp"; then
    rm -f "$tmp"
    echo -e "  ${RED}could not read the image's CA bundle${RESET}" >&2
    return 1
  fi
  cat "$dir/extra-ca.pem" >> "$tmp" && mv "$tmp" "$dir/ca-bundle.pem"

  # Java trust store for Gradle: the JDK's cacerts plus each certificate in
  # the file (keytool imports one certificate per call). Built in a throwaway
  # container and streamed out, so no root-owned file lands on the host.
  rm -f "$dir/java-truststore.p12"
  if [ "$with_java" = 1 ]; then
    tmp="$dir/java-truststore.p12.tmp"
    # shellcheck disable=SC2016  # expanded inside the container
    if ! docker compose run --rm --no-deps -T --user 0 --entrypoint sh \
          -v "$dir/extra-ca.pem:/tmp/extra-ca.pem:ro" claude-cli -c '
            set -e
            cd /tmp
            cp "$JAVA_HOME/lib/security/cacerts" store.p12
            awk "/BEGIN CERTIFICATE/{n++} n{print > (\"ca-\" n \".pem\")}" extra-ca.pem
            for c in ca-*.pem; do
              keytool -importcert -noprompt -keystore store.p12 \
                -storepass '"$BLUE_ZONE_CA_JAVA_PASS"' \
                -alias "blue-zone-extra-${c%.pem}" -file "$c" >/dev/null
            done
            cat store.p12' > "$tmp" 2>/dev/null \
       || [ ! -s "$tmp" ]; then
      rm -f "$tmp"
      echo -e "  ${RED}could not build the Java trust store${RESET}" >&2
      return 1
    fi
    mv "$tmp" "$dir/java-truststore.p12"
  fi
  chmod 644 "$dir"/*

  cat > "$project_root/$BLUE_ZONE_CA_COMPOSE_FILE" <<YAML
# AUTO-GENERATED by ai-scripts/lib/blue-zone-ca.sh from BLUE_ZONE_EXTRA_CA_FILE.
# Regenerated every run while it is set — do NOT edit by hand.
services:
  claude-cli:
    environment:
      - NODE_EXTRA_CA_CERTS=$BLUE_ZONE_CA_MOUNT/extra-ca.pem
      - SSL_CERT_FILE=$BLUE_ZONE_CA_MOUNT/ca-bundle.pem
      - CURL_CA_BUNDLE=$BLUE_ZONE_CA_MOUNT/ca-bundle.pem
      - GIT_SSL_CAINFO=$BLUE_ZONE_CA_MOUNT/ca-bundle.pem
      - REQUESTS_CA_BUNDLE=$BLUE_ZONE_CA_MOUNT/ca-bundle.pem
    volumes:
      # Read-only: the session cannot change what it trusts.
      - $dir:$BLUE_ZONE_CA_MOUNT:ro
YAML
}

# Lines for $GRADLE_USER_HOME/gradle.properties (lib/blue-zone-android.sh).
# Empty when no extra CA is configured.
blue_zone_ca_gradle_properties() {
  blue_zone_ca_enabled || return 0
  printf 'systemProp.javax.net.ssl.trustStore=%s\n' "$BLUE_ZONE_CA_JAVA_STORE"
  printf 'systemProp.javax.net.ssl.trustStoreType=PKCS12\n'
  printf 'systemProp.javax.net.ssl.trustStorePassword=%s\n' "$BLUE_ZONE_CA_JAVA_PASS"
}
