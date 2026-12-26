#!/bin/bash
# Release guard for the hidden -Fenny… debug launch switches.
#   scripts/check-debug-flags.sh <Fenny.app or executable> [root]
# The build users get must be built without FENNY_QA (./build.sh Release, no --qa). Checks:
#  1. Sources: the harmful switches' literals ("FennyTranscribeFile", "FennyModelsRoot",
#     "FennyIdleUnloadSeconds", "FennyMeasureReload") appear in App/Sources and Packages only inside
#     `#if FENNY_QA` or `#if DEBUG` (an `#else` branch of them is shipped code). -FennyTranscribeFile transcribes
#     files and prints the text.
#  2. Binary: no QA-build marker (LaunchArguments.qaBuildMarker — present iff FENNY_QA was set, i.e. every -Fenny…
#     QA switch is honoured) and none of the harmful switches or their harness code. Swift keeps string literals of
#     up to 15 bytes inline (invisible to `strings`), so the binary patterns are longer names; check 1 covers the rest.
# Exit 1 with the findings if anything is reachable.
set -euo pipefail
target="${1:-}"; root="${2:-$(cd "$(dirname "$0")/.." && pwd)}"
fail() { echo "ERROR: $*" >&2; exit 1; }
[ -n "$target" ] || fail "usage: $0 <Fenny.app|executable> [repo root]"

SOURCE_LITERALS='"FennyTranscribeFile"|"FennyModelsRoot"|"FennyIdleUnloadSeconds"|"FennyMeasureReload"'
BINARY_PATTERNS='QA build: debug launch switches are honoured|FennyTranscribeFile|FennyIdleUnloadSeconds|FennyMeasureReload|TranscribeFileDebug|DebugAudioFile|Fenny transcribe-file'

# 1. Prints "file:line:text" for each line with a harmful literal that is NOT inside #if FENNY_QA / #if DEBUG.
files=$(find "$root/App/Sources" "$root/Packages" -name '*.swift' -not -path '*/.build/*' -not -path '*/Tests/*' 2>/dev/null || true)
[ -n "$files" ] || fail "no Swift sources under $root"
hits=$(awk -v flags="$SOURCE_LITERALS" '
  FNR == 1 { n = 0 }
  /^[ \t]*#if/    { n++; qa[n] = ($0 ~ /^[ \t]*#if[ \t]+(FENNY_QA|DEBUG)[ \t]*($|\/\/)/) ? 1 : 0; next }
  /^[ \t]*#else/  { if (n > 0 && qa[n] == 1) qa[n] = 0; next }
  /^[ \t]*#elseif/{ if (n > 0) qa[n] = 0; next }
  /^[ \t]*#endif/ { if (n > 0) n--; next }
  {
    active = 0; for (i = 1; i <= n; i++) if (qa[i] == 1) active = 1
    if (!active && $0 ~ flags) print FILENAME ":" FNR ":" $0
  }' $files || true)
[ -z "$hits" ] || fail "harmful debug switches are reachable in shipped code (wrap them in #if FENNY_QA):
$hits"
echo "OK: harmful debug switches only inside #if FENNY_QA / #if DEBUG in the sources"

# 2. Every executable file in Contents/MacOS (a Debug build keeps its code in Fenny.debug.dylib next to a stub).
exe="$target"; [ -d "$target" ] && exe="$target/Contents/MacOS"
[ -e "$exe" ] || fail "no executable at $exe"
dump() { if [ -d "$exe" ]; then find "$exe" -type f -exec strings -a {} +; else strings -a "$exe"; fi; }
found=$(dump | grep -E -o "$BINARY_PATTERNS" | sort -u | tr '\n' ';' || true)
[ -z "$found" ] || fail "the binary is a QA build or contains debug switches: ${found%;} ($exe) — build with ./build.sh Release (no --qa)"
echo "OK: the binary is not a QA build and contains no harmful debug switches"
