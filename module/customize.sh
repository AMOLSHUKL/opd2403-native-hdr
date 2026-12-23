#!/system/bin/sh
# KernelSU Next / Magisk installer for OPD2403 Native HDR Stack (v1.0)
# Pure POSIX sh / busybox / toybox — zero Python dependency, zero stock binaries bundled.

# Allow dry-run testing without KernelSU ui_print / abort helpers
if ! command -v ui_print >/dev/null 2>&1; then
  ui_print() { printf '%s\n' "$*"; }
fi
if ! command -v abort >/dev/null 2>&1; then
  abort() { printf 'ABORT: %s\n' "$*" >&2; exit 1; }
fi

STOCK_QDCM="${STOCK_QDCM:-/vendor/etc/display/qdcm_calib_data_Dual_dsi_csot_nt36532_video_mode_panel_with_DSC.json}"
STOCK_SF="${STOCK_SF:-/system/bin/surfaceflinger}"
EXPECTED_SF_SHA256="f1984589d29680a091abc38626b7f29a0deec098f9ad47186b7570fd8137092f"
PATCH_OFFSET_DEC=4523828   # 0x450734
PATCH_OLD_HEX="081045bd"   # bd451008: ldr s8, [x0, #0x510]
PATCH_NEW_OCT='\037\040\003\325'  # 1f 20 03 d5 (d503201f: nop)

# ---------------------------------------------------------------------------
# 1. Device guard
# ---------------------------------------------------------------------------
MODEL="$(getprop ro.product.model 2>/dev/null)"
DEVICE="$(getprop ro.product.device 2>/dev/null)"
if [ "$MODEL" != "OPD2403" ] && [ "$DEVICE" != "OP5DAAL1" ]; then
  abort "Unsupported device (model='$MODEL', device='$DEVICE'). Expected OPD2403 / OP5DAAL1."
fi
ui_print "- Device verified: model=$MODEL device=$DEVICE"

# ---------------------------------------------------------------------------
# 2. QDCM JSON patcher (clone 23926-D65-HDR -> intents 304, 302, 308)
# ---------------------------------------------------------------------------
[ -f "$STOCK_QDCM" ] || abort "Missing stock QDCM JSON: $STOCK_QDCM"

QDCM_OUT="$MODPATH/vendor/etc/display/qdcm_calib_data_Dual_dsi_csot_nt36532_video_mode_panel_with_DSC.json"
mkdir -p "$MODPATH/vendor/etc/display"

if grep -q '"23926_DefaultP3_HDR"' "$STOCK_QDCM"; then
  ui_print "- Stock QDCM already contains 23926_DefaultP3_HDR; copying as-is."
  cp "$STOCK_QDCM" "$QDCM_OUT" || abort "Failed to copy QDCM JSON"
else
  grep -q '"23926-D65-HDR"' "$STOCK_QDCM" || abort "23926-D65-HDR entry not found in $STOCK_QDCM (OTA mismatch?)."
  ui_print "- Patching QDCM JSON (cloning 23926-D65-HDR -> 304/302/308)..."

  awk '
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
        l = comma ? "        }," : "        }"
      }
      print l
    }
  }
  {
    lines[NR] = $0
    if ($0 ~ /^        "23926-D65-HDR":[[:space:]]*\{/) {
      in_blk = 1
      bn = 0
    }
    if (in_blk) {
      bn++
      blk[bn] = $0
      if ($0 ~ /^        \},?[[:space:]]*$/) {
        in_blk = 0
      }
    }
  }
  END {
    if (bn == 0) {
      print "ERROR: 23926-D65-HDR block not extracted" > "/dev/stderr"
      exit 2
    }
    # Find closing braces of panel object ("    }") and root object ("}")
    last = NR
    while (last > 0 && lines[last] ~ /^[[:space:]]*$/) last--
    if (last < 3 || lines[last] !~ /^\}/ || lines[last - 1] !~ /^    \}/) {
      print "ERROR: unexpected QDCM JSON closing structure" > "/dev/stderr"
      exit 3
    }
    # Print all lines up to the last original entry closing brace
    for (i = 1; i <= last - 2; i++) {
      if (i == last - 2 && lines[i] ~ /^        \}[[:space:]]*$/) {
        print "        },"
      } else {
        print lines[i]
      }
    }
    emit_clone("23926_DefaultP3_HDR",  "304", "DefaultP3_HDR",  1)
    emit_clone("23926_StandardP3_HDR", "302", "StandardP3_HDR", 1)
    emit_clone("23926_EnhanceP3_HDR",  "308", "EnhanceP3_HDR",  0)
    print lines[last - 1]
    printf "%s", lines[last]
  }
  ' "$STOCK_QDCM" > "$QDCM_OUT" || abort "QDCM JSON patcher failed."
fi

# Verify all 3 cloned entries exist
for K in 23926_DefaultP3_HDR 23926_StandardP3_HDR 23926_EnhanceP3_HDR; do
  grep -q "\"$K\"" "$QDCM_OUT" || abort "Verification failed: missing $K in patched QDCM JSON."
done
ui_print "- QDCM JSON patched cleanly."

# ---------------------------------------------------------------------------
# 3. SurfaceFlinger 4-byte nop patcher (vaddr/offset 0x450734)
# ---------------------------------------------------------------------------
[ -f "$STOCK_SF" ] || abort "Missing SurfaceFlinger binary: $STOCK_SF"

SF_OUT="$MODPATH/system/bin/surfaceflinger"
mkdir -p "$MODPATH/system/bin"

SF_SHA256="$(sha256sum "$STOCK_SF" | awk '{print $1}')"
if [ "$SF_SHA256" != "$EXPECTED_SF_SHA256" ]; then
  abort "SurfaceFlinger SHA-256 mismatch ($SF_SHA256 != $EXPECTED_SF_SHA256). Firmware/OTA changed or already overlaid — aborting safely."
fi

OLD_HEX="$(dd if="$STOCK_SF" bs=1 skip="$PATCH_OFFSET_DEC" count=4 2>/dev/null | od -An -tx1 | tr -d ' \n')"
if [ "$OLD_HEX" != "$PATCH_OLD_HEX" ]; then
  abort "Unexpected instruction bytes at 0x450734: '$OLD_HEX' (expected '$PATCH_OLD_HEX'). OTA mismatch — aborting safely."
fi

cp "$STOCK_SF" "$SF_OUT" || abort "Failed to copy SurfaceFlinger."
printf "$PATCH_NEW_OCT" | dd of="$SF_OUT" bs=1 seek="$PATCH_OFFSET_DEC" count=4 conv=notrunc 2>/dev/null || abort "Failed to patch SurfaceFlinger."

VERIFY_HEX="$(dd if="$SF_OUT" bs=1 skip="$PATCH_OFFSET_DEC" count=4 2>/dev/null | od -An -tx1 | tr -d ' \n')"
if [ "$VERIFY_HEX" != "1f2003d5" ]; then
  abort "Post-patch verification failed at 0x450734: got '$VERIFY_HEX', expected '1f2003d5'."
fi
ui_print "- SurfaceFlinger patched cleanly at 0x450734 (bd451008 -> d503201f nop)."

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

ui_print "- OPD2403 Native HDR Stack v1.0 installed. Reboot to apply."
