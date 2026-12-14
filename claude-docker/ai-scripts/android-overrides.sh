#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# android-overrides.sh — sandbox copies of Android build files that the
# content denylist strips. Run ON YOUR MACHINE, from anywhere in the project.
#
# Gradle build files often name your company's Gradle/Maven mirror. When that
# name is on the denylist, settings.gradle, gradle-wrapper.properties, init
# scripts and the like never reach the blue zone, and nothing can build there.
# If the build only needs PUBLIC repositories, keep a reviewed sandbox copy of
# each such file — the mirror swapped for public repositories — in
#
#     android/blue-zone-overrides/<same path as under android/>
#
# It is an ordinary file in your repo: it goes through the same filters as
# everything else (a copy that still contains a denylisted string is dropped),
# and `bz-android prepare` puts it in place in the sandbox when the real file
# is missing. Your real files are never touched; sync-back never copies the
# sandbox copies over them.
#
# Usage:
#   ./ai-scripts/android-overrides.sh          create copies of the stripped
#                                              build files (never overwrites)
#                                              and show the lines to change
#   ./ai-scripts/android-overrides.sh check    list copies that would still
#                                              be dropped
# ─────────────────────────────────────────────────────────────────────────────
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../blue-zone.config.sh
source "$SCRIPT_DIR/../blue-zone.config.sh"
cd "$SCRIPT_DIR/.."

ANDROID_DIR=android
OVERRIDES="$ANDROID_DIR/blue-zone-overrides"

say()  { printf '\033[0;36m[overrides]\033[0m %s\n' "$*"; }
warn() { printf '\033[0;33m[overrides]\033[0m %s\n' "$*"; }
die()  { printf '\033[0;31m[overrides]\033[0m %s\n' "$*" >&2; exit 1; }

[ -d "$ANDROID_DIR" ] || die "no $ANDROID_DIR/ folder in $(pwd)."

PATTERN_FILE="$(mktemp)"
trap 'rm -f "$PATTERN_FILE"' EXIT
blue_zone_denylist_strings > "$PATTERN_FILE"
[ -s "$PATTERN_FILE" ] || die "the content denylist is empty — nothing is stripped for its contents, so no copies are needed."

# Is this android/-relative path removed by a filename rule? Those files are
# red zone on purpose (signing keys, gradle.properties, ...) and are handled by
# bz-android's own placeholders, not by copies. Same matching as sync-back.sh.
is_red_by_name() {
  local rel="$1" pattern name
  while IFS= read -r pattern; do
    [ -n "$pattern" ] || continue
    name="${pattern%/}"; name="${name#\*\*/}"
    [ -n "$name" ] || continue
    case "$pattern" in
      */) case "/$rel/" in */"$name"/*) return 0 ;; esac ;;
      *)  case "${rel##*/}" in $name) return 0 ;; esac ;;
    esac
  done < <(blue_zone_all_patterns_for "$ANDROID_DIR")
  return 1
}

# Gradle build files under android/ (not build output, not the copies).
build_files() {
  (cd "$ANDROID_DIR" && find . \
      \( -name build -o -name .gradle -o -name .cxx -o -name node_modules \
         -o -path ./blue-zone-overrides \) -prune -o \
      -type f \( -name '*.gradle' -o -name '*.gradle.kts' \
                 -o -name 'gradle-wrapper.properties' -o -name '*.versions.toml' \) \
      -print | sed 's|^\./||' | LC_ALL=C sort)
}

show_hits() {
  blue_zone_unmarked_denylist_hits "$PATTERN_FILE" "$1" | sed 's/^/      line /'
}

cmd_init() {
  local rel created=0 kept=0 stripped=0
  while IFS= read -r rel; do
    is_red_by_name "$rel" && continue
    [ -n "$(blue_zone_unmarked_denylist_hits "$PATTERN_FILE" "$ANDROID_DIR/$rel")" ] || continue
    stripped=$((stripped + 1))
    if [ -e "$OVERRIDES/$rel" ]; then
      kept=$((kept + 1))
      continue
    fi
    mkdir -p "$(dirname "$OVERRIDES/$rel")"
    cp "$ANDROID_DIR/$rel" "$OVERRIDES/$rel"
    created=$((created + 1))
    say "created $OVERRIDES/$rel — change these lines:"
    show_hits "$OVERRIDES/$rel"
  done < <(build_files)

  if [ "$stripped" -eq 0 ]; then
    say "no Gradle build file under $ANDROID_DIR/ is stripped by the denylist."
    return 0
  fi
  [ "$kept" -gt 0 ] && say "$kept copy/copies already existed and were left as they are."
  [ "$created" -gt 0 ] || { cmd_check; return; }
  cat <<'EOF'

Next:
  1. Edit each copy so it uses public repositories instead of the mirror:
       repositories { google(); mavenCentral(); gradlePluginPortal() }
       distributionUrl=https\://services.gradle.org/distributions/gradle-<version>-bin.zip
     Keep the same Gradle version. Drop mirror credentials entirely.
  2. ./ai-scripts/android-overrides.sh check
  3. Review and commit android/blue-zone-overrides/ — it is ordinary source.
  4. Start a new session; `bz-android test` puts the copies in place.
EOF
}

cmd_check() {
  local rel bad=0 n=0
  [ -d "$OVERRIDES" ] || { say "no $OVERRIDES/ yet — run without arguments to create it."; return 0; }
  while IFS= read -r rel; do
    n=$((n + 1))
    if [ -n "$(blue_zone_unmarked_denylist_hits "$PATTERN_FILE" "$OVERRIDES/$rel")" ]; then
      warn "$OVERRIDES/$rel still contains a denylisted string — it would be dropped:"
      show_hits "$OVERRIDES/$rel"
      bad=1
    fi
    [ -e "$ANDROID_DIR/$rel" ] || warn "$OVERRIDES/$rel has no counterpart $ANDROID_DIR/$rel (typo in the path?)"
  done < <(cd "$OVERRIDES" && find . -type f ! -name README.md | sed 's|^\./||' | LC_ALL=C sort)
  if [ "$bad" -eq 0 ]; then
    say "$n copy/copies OK — none contains a denylisted string."
  else
    return 1
  fi
}

case "${1:-}" in
  ''|init) cmd_init ;;
  check)   cmd_check ;;
  *) sed -n '2,27p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
