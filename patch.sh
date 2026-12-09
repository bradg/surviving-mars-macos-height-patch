#!/bin/bash
#
# Surviving Mars (Steam, macOS) — fix for launch crash on macOS 27
# "Invalid view geometry: height is NaN" / EXC_BAD_INSTRUCTION (SIGILL)
#
# Changes exactly 4 bytes in MarsSteam, and ONLY if the file is byte-for-byte
# the known Steam build (verified by SHA-256). See README.md for the details.
#
# Usage:
#   bash patch.sh                 # patch the default Steam install
#   bash patch.sh --check         # report status only, change nothing
#   bash patch.sh --restore       # put the original binary back from the backup
#   bash patch.sh [options] PATH  # PATH = MarsSteam.app, or the MarsSteam binary
#
# Uses only tools that ship with macOS: shasum, xxd, dd, cmp, cp, mv.

set -euo pipefail

# ---- The only build this script will touch ---------------------------------
# Steam build CFBundleVersion "05-09-2022_14:44:56", 11,162,416 bytes.
ORIGINAL_SHA256="736c5ccd8d651f280841108389a4770dcf6cd6c8624236336f3f00d9b04bba24"
PATCHED_SHA256="1e37cfebf9818ea57aa5fed78b95a27c081e4e006fe24aca8ad47767fd2802c2"
EXPECTED_SIZE=11162416

# File offset of the instruction inside -[AppDelegate applicationDidFinishLaunching:]
# (virtual address 0x1005dee2f).
OFFSET=$((0x5dee2f))
ORIGINAL_BYTES="0f1045b8"   # movups -0x48(%rbp),%xmm0   <- reads uninitialised stack memory
PATCHED_BYTES="0f57c090"    # xorps  %xmm0,%xmm0 ; nop    <- window origin = (0, 0)

DEFAULT_APP="$HOME/Library/Application Support/Steam/steamapps/common/Surviving Mars/MarsSteam.app"
BACKUP_SUFFIX=".original-${ORIGINAL_SHA256:0:12}"
# ---------------------------------------------------------------------------

die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
info() { printf '%s\n' "$*"; }

sha256() { shasum -a 256 "$1" | awk '{print $1}'; }
bytes_at_offset() { xxd -s "$OFFSET" -l 4 -p "$1"; }

MODE="patch"
TARGET=""
for arg in "$@"; do
  case "$arg" in
    --check)   MODE="check" ;;
    --restore) MODE="restore" ;;
    -h|--help) sed -n '2,17p' "$0"; exit 0 ;;
    -*)        die "unknown option: $arg" ;;
    *)         TARGET="$arg" ;;
  esac
done
TARGET="${TARGET:-$DEFAULT_APP}"

# Accept either the .app bundle or the binary itself.
if [[ -d "$TARGET" ]]; then
  BIN="$TARGET/Contents/MacOS/MarsSteam"
else
  BIN="$TARGET"
fi
[[ -f "$BIN" ]] || die "MarsSteam binary not found at: $BIN
  If your Steam library is elsewhere, pass the path to MarsSteam.app as an argument."

BACKUP="$BIN$BACKUP_SUFFIX"
info "Binary: $BIN"

# Refuse to modify a running game.
if [[ "$MODE" != "check" ]] && pgrep -f "$BIN" >/dev/null 2>&1; then
  die "Surviving Mars is running. Quit it first."
fi

current_sha="$(sha256 "$BIN")"

# ---- restore ---------------------------------------------------------------
if [[ "$MODE" == "restore" ]]; then
  [[ -f "$BACKUP" ]] || die "no backup found at: $BACKUP"
  [[ "$(sha256 "$BACKUP")" == "$ORIGINAL_SHA256" ]] \
    || die "backup does not match the original SHA-256; refusing to restore from it."
  cp -p "$BACKUP" "$BIN.tmp-restore"
  mv -f "$BIN.tmp-restore" "$BIN"
  [[ "$(sha256 "$BIN")" == "$ORIGINAL_SHA256" ]] || die "restore verification failed."
  info "Restored the original binary (SHA-256 verified). Backup kept at: $BACKUP"
  exit 0
fi

# ---- identify the file -----------------------------------------------------
if [[ "$current_sha" == "$PATCHED_SHA256" ]]; then
  info "Status: ALREADY PATCHED (SHA-256 matches). Nothing to do."
  exit 0
fi

if [[ "$current_sha" != "$ORIGINAL_SHA256" ]]; then
  size="$(stat -f '%z' "$BIN")"
  die "Status: UNKNOWN BUILD — not modified.
  SHA-256: $current_sha
  Size:    $size bytes (expected $EXPECTED_SIZE)
  This script only patches the exact Steam build it was written for.
  A different build may have the same bug at a different location; please open an issue
  with the SHA-256 above rather than forcing the patch."
fi

# Belt and braces: the hash already guarantees this, but check the 4 bytes too.
[[ "$(bytes_at_offset "$BIN")" == "$ORIGINAL_BYTES" ]] \
  || die "unexpected bytes at offset; not modifying."

if [[ "$MODE" == "check" ]]; then
  info "Status: ORIGINAL, UNPATCHED (SHA-256 matches the known Steam build). Run without --check to patch."
  exit 0
fi

# ---- backup ----------------------------------------------------------------
if [[ -f "$BACKUP" ]]; then
  [[ "$(sha256 "$BACKUP")" == "$ORIGINAL_SHA256" ]] \
    || die "a file already exists at $BACKUP but is not the original; move it aside and retry."
  info "Backup already present and verified: $BACKUP"
else
  cp -p "$BIN" "$BACKUP"
  [[ "$(sha256 "$BACKUP")" == "$ORIGINAL_SHA256" ]] || die "backup verification failed."
  info "Backup written and verified: $BACKUP"
fi

# ---- patch a copy, verify, then swap it in ---------------------------------
TMP="$BIN.tmp-patch"
trap 'rm -f "$TMP"' EXIT
cp -p "$BIN" "$TMP"

printf "$(printf '%s' "$PATCHED_BYTES" | sed 's/../\\x&/g')" \
  | dd of="$TMP" bs=1 seek="$OFFSET" count=4 conv=notrunc status=none

[[ "$(sha256 "$TMP")" == "$PATCHED_SHA256" ]] \
  || die "patched copy failed SHA-256 verification; original left untouched."

# Confirm every differing byte lies inside the 4-byte instruction (3 actually change:
# the first byte, 0f, is the same before and after). cmp -l prints 1-based positions.
diffs="$(cmp -l "$BIN" "$TMP" || true)"
diff_count="$(printf '%s\n' "$diffs" | grep -c . || true)"
[[ "$diff_count" == "3" ]] || die "expected 3 changed bytes, got $diff_count; original left untouched."
while read -r pos _; do
  (( pos > OFFSET && pos <= OFFSET + 4 )) \
    || die "unexpected change at byte $pos; original left untouched."
done <<< "$diffs"

mv -f "$TMP" "$BIN"
trap - EXIT

[[ "$(sha256 "$BIN")" == "$PATCHED_SHA256" ]] || die "post-install verification failed."
info "Patched successfully (one 4-byte instruction replaced, SHA-256 verified)."
if [[ "$TARGET" == "$DEFAULT_APP" ]]; then
  info "To undo:  bash \"$0\" --restore"
else
  info "To undo:  bash \"$0\" --restore \"$TARGET\""
fi
