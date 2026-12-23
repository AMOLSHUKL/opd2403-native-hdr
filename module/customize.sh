#!/system/bin/sh
# KernelSU Next / Magisk installer for OPD2403 Native HDR Stack (v1.0.2)
# Pure POSIX sh / BusyBox / toybox — zero Python dependency, zero stock binaries bundled.

# Allow dry-run testing without KernelSU ui_print / abort helpers
if ! command -v ui_print >/dev/null 2>&1; then
  ui_print() { printf '%s\n' "$*"; }
fi
if ! command -v abort >/dev/null 2>&1; then
  abort() { printf 'ABORT: %s\n' "$*" >&2; exit 1; }
fi

STOCK_QDCM="${STOCK_QDCM:-/vendor/etc/display/qdcm_calib_data_Dual_dsi_csot_nt36532_video_mode_panel_with_DSC.json}"
STOCK_SF="${STOCK_SF:-/system/bin/surfaceflinger}"
PATCH_OLD_HEX="081045bd"           # bd451008: ldr s8, [x0, #0x510]
PATCH_NEW_OCT='\037\040\003\325'   # 1f 20 03 d5 (d503201f: nop)
# Unique 44-byte ARM64 sequence covering 0x450710..0x45073b (08 10 45 bd is at +36)
SF_PATTERN_HEX="080340f9088152f8096b68f80003088b290d40f920013fd6080040f9085540f900013fd6081045bd080340f9"

# ---------------------------------------------------------------------------
# 1. Device guard
# ---------------------------------------------------------------------------
MODEL="$(getprop ro.product.model 2>/dev/null)"
DEVICE="$(getprop ro.product.device 2>/dev/null)"
BUILD_ID="$(getprop ro.build.display.id 2>/dev/null)"
if [ "$MODEL" != "OPD2403" ] && [ "$DEVICE" != "OP5DAAL1" ]; then
  abort "Unsupported device (model='$MODEL', device='$DEVICE'). Expected OPD2403 / OP5DAAL1."
fi
ui_print "- Device verified: model=$MODEL device=$DEVICE build=$BUILD_ID"

# ---------------------------------------------------------------------------
# 2. Busybox-safe streaming QDCM JSON patcher (intents 304, 302, 308)
# ---------------------------------------------------------------------------
TMP_DIR="$(mktemp -d 2>/dev/null || echo "${MODPATH}/.tmp_hdr")"
mkdir -p "$TMP_DIR"
trap 'rm -rf "$TMP_DIR"' EXIT

if [ ! -f "$STOCK_QDCM" ]; then
  ui_print "! Available /vendor/etc/display/qdcm_calib_data_*.json:"
  for f in /vendor/etc/display/qdcm_calib_data_*.json; do
    [ -f "$f" ] && ui_print "    $f"
  done
  abort "Missing stock QDCM JSON: $STOCK_QDCM"
fi

QDCM_OUT="$MODPATH/vendor/etc/display/qdcm_calib_data_Dual_dsi_csot_nt36532_video_mode_panel_with_DSC.json"
mkdir -p "$MODPATH/vendor/etc/display"

if grep -q '"23926_DefaultP3_HDR"' "$STOCK_QDCM"; then
  ui_print "- Stock QDCM already contains 23926_DefaultP3_HDR; copying as-is."
  cp "$STOCK_QDCM" "$QDCM_OUT" || abort "Failed to copy QDCM JSON ($STOCK_QDCM -> $QDCM_OUT)"
else
  if ! grep -q '"23926-D65-HDR"' "$STOCK_QDCM"; then
    abort "23926-D65-HDR entry not found in $STOCK_QDCM (build=$BUILD_ID). Open a GitHub issue with your panel QDCM header."
  fi
  ui_print "- Patching QDCM JSON (streaming Busybox-safe mode -> 304/302/308)..."

  TMP_BLK="$TMP_DIR/d65_hdr.blk"
  TMP_ERR="$TMP_DIR/qdcm.err"

  # Pass 1: stream out only the 23926-D65-HDR object using brace-depth tracking
  awk '
    BEGIN { found = 0; in_blk = 0; depth = 0 }
    {
      if (!in_blk && $0 ~ /"23926-D65-HDR"[[:space:]]*:[[:space:]]*\{/) {
        found = 1
        in_blk = 1
        depth = 0
      }
      if (in_blk) {
        print $0
        s = $0
        n1 = gsub(/\{/, "{", s)
        n2 = gsub(/\}/, "}", s)
        depth += (n1 - n2)
        if (depth <= 0) {
          in_blk = 0
          exit 0
        }
      }
    }
    END {
      if (!found) {
        print "23926-D65-HDR block not found" > "/dev/stderr"
        exit 2
      }
      if (in_blk) {
        print "23926-D65-HDR block was unterminated (depth=" depth ")" > "/dev/stderr"
        exit 3
      }
    }
  ' "$STOCK_QDCM" > "$TMP_BLK" 2> "$TMP_ERR"
  RC=$?
  if [ "$RC" -ne 0 ] || [ ! -s "$TMP_BLK" ]; then
    ERR_MSG="$(cat "$TMP_ERR" 2>/dev/null)"
    abort "QDCM Pass 1 (extract 23926-D65-HDR) failed (rc=$RC): ${ERR_MSG:-empty block}"
  fi

  # Pass 2: locate the last 3 non-empty lines (entry close, panel close, root close)
  # without buffering the entire 5.9 MB file in awk memory.
  CLOSING_INFO="$(awk '
    {
      s = $0
      sub(/\r$/, "", s)
      if (s ~ /[^[:space:]]/) {
        l3 = l2; n3 = n2
        l2 = l1; n2 = n1
        l1 = s;  n1 = NR
      }
    }
    END {
      if (n1 == 0 || n2 == 0 || n3 == 0) {
        print "ERR: fewer than 3 non-empty lines" > "/dev/stderr"
        exit 2
      }
      if (l1 !~ /^[[:space:]]*\}[[:space:]]*$/ || l2 !~ /^[[:space:]]*\}[[:space:]]*$/) {
        print "ERR: unexpected closing lines: [" l2 "] / [" l1 "]" > "/dev/stderr"
        exit 3
      }
      print n3 " " n2 " " n1
    }
  ' "$STOCK_QDCM" 2> "$TMP_ERR")"
  RC=$?
  if [ "$RC" -ne 0 ] || [ -z "$CLOSING_INFO" ]; then
    ERR_MSG="$(cat "$TMP_ERR" 2>/dev/null)"
    abort "QDCM Pass 2 (find closing braces) failed (rc=$RC): ${ERR_MSG:-no info}"
  fi
  N_ENTRY="$(printf '%s\n' "$CLOSING_INFO" | awk '{print $1}')"
  N_PANEL="$(printf '%s\n' "$CLOSING_INFO" | awk '{print $2}')"
  N_ROOT="$(printf '%s\n' "$CLOSING_INFO" | awk '{print $3}')"

  # Pass 3: stream stock JSON up to N_ENTRY, emit 3 clones from TMP_BLK, close cleanly
  awk -v blkfile="$TMP_BLK" -v n_entry="$N_ENTRY" -v n_panel="$N_PANEL" -v n_root="$N_ROOT" '
    function emit_clone(key, intent, iname, comma,    i, l) {
      for (i = 1; i <= bn; i++) {
        l = blk[i]
        if (i == 1) {
          sub(/"23926-D65-HDR"/, "\"" key "\"", l)
        } else if (l ~ /"RenderIntent":[[:space:]]*[0-9]+/) {
          sub(/"RenderIntent":[[:space:]]*[0-9]+/, "\"RenderIntent\": " intent, l)
        } else if (l ~ /"RenderIntentName":[[:space:]]*"[^"]*"/) {
          sub(/"RenderIntentName":[[:space:]]*"[^"]*"/, "\"RenderIntentName\": \"" iname "\"", l)
        } else if (i == bn) {
          sub(/\}[[:space:],]*$/, (comma ? "}," : "}"), l)
        }
        print l
      }
    }
    BEGIN {
      bn = 0
      while ((getline bl < blkfile) > 0) {
        bn++
        blk[bn] = bl
      }
      close(blkfile)
      if (bn == 0) {
        print "ERR: failed reading extracted block file" > "/dev/stderr"
        exit 4
      }
    }
    NR < n_entry { print $0; next }
    NR == n_entry {
      l = $0
      if (l ~ /\}[[:space:]]*$/) {
        sub(/\}[[:space:]]*$/, "},", l)
      }
      print l
      emit_clone("23926_DefaultP3_HDR",  "304", "DefaultP3_HDR",  1)
      emit_clone("23926_StandardP3_HDR", "302", "StandardP3_HDR", 1)
      emit_clone("23926_EnhanceP3_HDR",  "308", "EnhanceP3_HDR",  0)
      next
    }
    NR == n_panel { print $0; next }
    NR == n_root { printf "%s", $0; next }
  ' "$STOCK_QDCM" > "$QDCM_OUT" 2> "$TMP_ERR"
  RC=$?
  if [ "$RC" -ne 0 ] || [ ! -s "$QDCM_OUT" ]; then
    ERR_MSG="$(cat "$TMP_ERR" 2>/dev/null)"
    abort "QDCM Pass 3 (write patched JSON) failed (rc=$RC): ${ERR_MSG:-empty output}"
  fi
fi

# Verify all 3 cloned entries exist
for K in 23926_DefaultP3_HDR 23926_StandardP3_HDR 23926_EnhanceP3_HDR; do
  grep -q "\"$K\"" "$QDCM_OUT" || abort "Verification failed: missing $K in patched QDCM JSON."
done
ui_print "- QDCM JSON patched cleanly."

# ---------------------------------------------------------------------------
# 3. SurfaceFlinger 4-byte nop patcher (fast path + cross-version pattern scan)
# ---------------------------------------------------------------------------
[ -f "$STOCK_SF" ] || abort "Missing SurfaceFlinger binary: $STOCK_SF"

SF_OUT="$MODPATH/system/bin/surfaceflinger"
mkdir -p "$MODPATH/system/bin"

SF_SHA256="$(sha256sum "$STOCK_SF" | awk '{print $1}')"
TARGET_OFFSET=""
FAST_PATH_LABEL=""

if [ -z "${FORCE_PATTERN_SCAN:-}" ]; then
  case "$SF_SHA256" in
    f1984589d29680a091abc38626b7f29a0deec098f9ad47186b7570fd8137092f)
      TARGET_OFFSET=4523828          # 0x450734
      FAST_PATH_LABEL="OxygenOS 16.0.1.301"
      ;;
    f45f63e40acd630d5de73ac6f0f7d14f248ad2eb58ee130db92ab36b0ab2b2dc)
      TARGET_OFFSET=5695364          # 0x56e784
      FAST_PATH_LABEL="OxygenOS 17 (community build)"
      ;;
  esac
fi

if [ -n "$TARGET_OFFSET" ]; then
  ui_print "- SurfaceFlinger matches $FAST_PATH_LABEL fast-path SHA-256 (offset $TARGET_OFFSET)."
  OLD_HEX="$(dd if="$STOCK_SF" bs=1 skip="$TARGET_OFFSET" count=4 2>/dev/null | od -An -tx1 | tr -d ' \n')"
  if [ "$OLD_HEX" != "$PATCH_OLD_HEX" ]; then
    abort "Fast-path byte mismatch at offset $TARGET_OFFSET: got '$OLD_HEX', expected '$PATCH_OLD_HEX'."
  fi
else
  ui_print "- Running cross-version ARM64 pattern scan on SurfaceFlinger (build=$BUILD_ID)..."
  command -v hexdump >/dev/null 2>&1 || abort "hexdump applet missing; cannot run cross-version pattern scan."

  SCAN_RES="$(hexdump -ve '64/1 "%02x" "\n"' "$STOCK_SF" 2>/dev/null | awk -v pat="$SF_PATTERN_HEX" '
    {
      cur = $0
      if (NR > 1) {
        buf = prev cur
        search = buf
        start = 0
        while ((idx = index(search, pat)) > 0) {
          pos = start + idx - 1
          if (pos < 128) {
            cnt++
            off = prev_base + int(pos / 2)
          }
          start += idx
          search = substr(buf, start + 1)
        }
      }
      prev = cur
      prev_base = (NR - 1) * 64
    }
    END {
      if (NR == 1) {
        idx = index(prev, pat)
        if (idx > 0) { cnt = 1; off = int((idx - 1) / 2) }
      }
      print cnt + 0, off + 0
    }
  ')"
  MATCH_COUNT="$(printf '%s\n' "$SCAN_RES" | awk '{print $1}')"
  MATCH_OFFSET="$(printf '%s\n' "$SCAN_RES" | awk '{print $2}')"

  if [ "$MATCH_COUNT" -ne 1 ]; then
    abort "SurfaceFlinger pattern match count=$MATCH_COUNT (expected 1). Build='$BUILD_ID' SHA-256='$SF_SHA256'. Open a GitHub issue with these two values."
  fi
  TARGET_OFFSET=$((MATCH_OFFSET + 36))
  OLD_HEX="$(dd if="$STOCK_SF" bs=1 skip="$TARGET_OFFSET" count=4 2>/dev/null | od -An -tx1 | tr -d ' \n')"
  if [ "$OLD_HEX" != "$PATCH_OLD_HEX" ]; then
    abort "Pattern hit at offset $MATCH_OFFSET but instruction at +36 ($TARGET_OFFSET) is '$OLD_HEX' (expected '$PATCH_OLD_HEX')."
  fi
  ui_print "- Unique pattern match found at offset $MATCH_OFFSET -> patching $TARGET_OFFSET"
fi

cp "$STOCK_SF" "$SF_OUT" || abort "Failed to copy SurfaceFlinger."
printf "$PATCH_NEW_OCT" | dd of="$SF_OUT" bs=1 seek="$TARGET_OFFSET" count=4 conv=notrunc 2>/dev/null || abort "Failed to patch SurfaceFlinger."

VERIFY_HEX="$(dd if="$SF_OUT" bs=1 skip="$TARGET_OFFSET" count=4 2>/dev/null | od -An -tx1 | tr -d ' \n')"
if [ "$VERIFY_HEX" != "1f2003d5" ]; then
  abort "Post-patch verification failed at $TARGET_OFFSET: got '$VERIFY_HEX', expected '1f2003d5'."
fi
ui_print "- SurfaceFlinger patched cleanly at offset $TARGET_OFFSET (bd451008 -> d503201f nop)."

# ---------------------------------------------------------------------------
# 4. Permissions and SELinux contexts
# ---------------------------------------------------------------------------
if [ -z "${DRY_RUN:-}" ]; then
  set_perm_recursive "$MODPATH" 0 0 0755 0644
  set_perm "$MODPATH/system/bin" 0 2000 0755 u:object_r:system_file:s0
  set_perm "$SF_OUT" 0 2000 0755 u:object_r:surfaceflinger_exec:s0
  set_perm "$QDCM_OUT" 0 0 0644 u:object_r:vendor_configs_file:s0
  set_perm "$MODPATH/vendor/etc/displayconfig/display_id_4630946941668558211.xml" 0 0 0644 u:object_r:vendor_configs_file:s0
  set_perm "$MODPATH/vendor/etc/display/backlight_calib_Dual_dsi_csot_nt36532_video_mode_panel_with_DSC.xml" 0 0 0644 u:object_r:vendor_configs_file:s0
  set_perm "$MODPATH/system_ext/etc/permissions/oplus.display.hdr_uidimming.xml" 0 0 0644 u:object_r:system_file:s0
fi

ui_print "- OPD2403 Native HDR Stack v1.0.2 installed. Reboot to apply."
