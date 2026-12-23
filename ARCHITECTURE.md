# OPD2403 Native HDR Stack — Technical Architecture

Engineering reference documenting the 5 independent OxygenOS `16.0.1.301` gates resolved on the OnePlus Pad 2 (`OPD2403` / `OP5DAAL1`, CSOT-Novatek `Dual_dsi_csot_nt36532_video_mode_panel_with_DSC`, single-zone IPS LCD, `panel0-backlight max=2047`, `NormalMax=1798` = `600.2245` nits, `MaxPanel=2047` = `846.09483` nits).

---

## Gate 1: Missing Calibrated `DisplayDeviceConfig` XML & UI Dimming Flag

- **Root cause:** OxygenOS lacked a calibrated `display_id_4630946941668558211.xml` (`DisplayDeviceConfig`) and did not declare `oplus.software.display.enhance_brightness_with_uidimming` for the Pad 2 panel.
- **Fix:**
  - `vendor/etc/displayconfig/display_id_4630946941668558211.xml`: unscaled factory CSOT-Novatek brightness spline (`4.5377..846.0948` nits), `transitionPoint = 0.8784` (`600.2245` nits), `highBrightnessMode enabled="true"`, and `sdrHdrRatioMap` (`8.0×` at `2..100` nits, `2.82×` at `300` nits, `1.41×` at `600` nits, `1.0×` at `846.095` nits).
  - `system_ext/etc/permissions/oplus.display.hdr_uidimming.xml`: declares only `oplus.software.display.enhance_brightness_with_uidimming`.

---

## Gate 2: Oplus Brightness Scale Mismatch & Orientation Parity (`AospHdrBridge v1.2`)

- **Root cause:**
  - Oplus's `DisplayPowerController` / `LocalDisplayDeviceExtImpl` kept `hdrBrightness == sdrBrightness` in the `2.0..2047.0` hardware scale even when AOSP `HdrBrightnessModifier` entered `HBM_HDR`.
  - In native landscape (`ROT_0`, `3000×2120`), SDM assigned `SurfaceView[LoupeActivity]` (`RGBA16161616F_UBWC`) to an `SDE` pipe running `tone_mapping_core_static()`, while portrait/Recents fell back to `GPU_TARGET` (`CLIENT` composition) — producing starkly different contrast and saturation between orientations.
- **Fix (`AospHdrBridge-v1.2.apk`, LSPosed scoped to `android`):**
  - Bridges `HdrBrightnessModifier`'s `HBM_HDR` transition directly into `LocalDisplayDevice.requestDisplayStateLocked` on the primary internal display (`local:4630946941668558211`) only.
  - Serialized `HandlerThread` dispatch with immediate `HBM_HDR` enter and `300 ms` exit debounce (prevents rotation thrashing and stuck brightness).
  - Safety guards: ignores `state != STATE_ON`, `sdrBrightness <= 0`, `NaN`, or non-internal displays; clamps `hdrBrightness` to `[sdrBrightness, min(maxPanelBrightness, 2047.0f)]`.
  - Calls `SurfaceFlinger` binder transaction **`1008`** (`disableHWC=1` on `HBM_HDR` enter, `0` on debounced exit / screen off) outside `DisplayManagerService.mSyncRoot` with a one-shot failure latch. This forces consistent `GPU_TARGET` composition across landscape, portrait, and Recents while leaving normal SDR usage on HWC `DEVICE` composition.

---

## Gate 3: Missing QDCM HDR Render Intents (`304`, `302`, `308`)

- **Root cause:** Stock `qdcm_calib_data_Dual_dsi_csot_nt36532_video_mode_panel_with_DSC.json` contained 24 entries, including `23926-D65-HDR` (`RenderIntent: 0`), but lacked HDR entries for Natural (`304`), Pro (`302`), and Vivid (`308`). SDM logged: `Fall back to sdr mode since render intent 304 is not support in hdr`.
- **Fix (`customize.sh` pure POSIX `awk` patcher):**
  - Clones the stock `23926-D65-HDR` block (preserving all LUT blobs, `PostBlendHdrBlob`, `ColorPrimaries`, `GammaTransfer`, and `WhitePoint`) into:
    - `23926_DefaultP3_HDR` (`RenderIntent: 304`, `RenderIntentName: "DefaultP3_HDR"`, `DynamicRange: "HDR"`)
    - `23926_StandardP3_HDR` (`RenderIntent: 302`, `RenderIntentName: "StandardP3_HDR"`, `DynamicRange: "HDR"`)
    - `23926_EnhanceP3_HDR` (`RenderIntent: 308`, `RenderIntentName: "EnhanceP3_HDR"`, `DynamicRange: "HDR"`)
  - Result: 27 entries; SDM enters `Dynamice_range HDR` (`GAMUT NEW OK (0)`) with zero SDR fallback warnings.

---

## Gate 4: Missing `backlight_calib` XML & `disable_stc_dimming=0`

- **Root cause:** `BackLightNitsParserImp` failed with `file not found` / `ret -2` because no `backlight_calib_Dual_dsi_csot_nt36532_video_mode_panel_with_DSC.xml` existed, and STC digital dimming was disabled by default.
- **Fix:**
  - `vendor/etc/display/backlight_calib_Dual_dsi_csot_nt36532_video_mode_panel_with_DSC.xml`: 52 monotonic points (`0..2047` / `1.191703..846.094830` nits) derived from factory `display_brightness_config_csot-novatek.xml`.
  - `system.prop`: `persist.sys.feature.uhdr.support=1` and `vendor.display.disable_stc_dimming=0`.
  - Result: `BackLightNitsFactoryIntfImp` and `DigitalDimming` (`dimming_enabled_=1`) initialize cleanly with zero `ret -2` errors.

---

## Gate 5: Hardcoded `SurfaceFlinger` `whitePointNits` Overwrite (`0x450734`)

- **Root cause:** Disassembly of `/system/bin/surfaceflinger` (`11,157,056` B, SHA-256 `f1984589d29680a091abc38626b7f29a0deec098f9ad47186b7570fd8137092f`) proved:
  1. `OplusFeatureEdrEnhanceBrightness` in `oplus-services.jar` is strictly a passive listener (`SurfaceControlEdrLayerInfoListener.onEdrInfoChanged`) with zero binder calls to enable `EDREngine` or populate its `BrightnessInfo`.
  2. When Oplus's `EDREngine` is inactive, `[layer + 0x4c4]` stays `0`.
  3. On non-PQ/HLG layers, `0x450700` loads `sdrWhitePointNits` (`[x0 + 0x514]`), but when `[layer + 0x4c4] == 0`, execution falls through to **`0x450734`**, which unconditionally overwrites `s8` with `displayBrightnessNits` (`[x0 + 0x510]`) — clamping `dimmingRatio` to `1.000000` and blowing out highlights 5×.
- **Exact disassembly (`0x450700..0x450780`):**

```text
450700: bd451408  ldr   s8, [x0, #0x514]    ; s8 = outputState.sdrWhitePointNits
450704: 35000bd9  cbnz  w25, 0x45087c       ; if RANGE_EXTENDED: FP16 keeps s8; non-FP16 multiplies by desiredHdrSdrRatio
450708: 39531288  ldrb  w8, [x20, #0x4c4]   ; Oplus EDREngine per-layer active flag
45070c: 37001be8  tbnz  w8, #0x0, 0x450a88  ; if 1: s8 *= [x20 + 0x590], then b 0x450738
450710..450730:   <read-only outputState lookup into x0>
450734: bd451008  ldr   s8, [x0, #0x510]    ; *** OVERWRITES s8 with displayBrightnessNits ***
450738..450758:   <read-only outputState lookup into x0>
45075c: bd451000  ldr   s0, [x0, #0x510]    ; s0 = displayBrightnessNits
450768: 1e201900  fdiv  s0, s8, s0          ; dimmingRatio = s8 / displayBrightnessNits
45077c: bd057ea0  str   s0, [x21, #0x57c]   ; store dimmingRatio (HWC only; NOT read by RenderEngine)
450780: bd057aa8  str   s8, [x21, #0x578]   ; store whitePointNits (sole value read by RenderEngine @ 0x2b1a84)
```

- **Fix (`customize.sh`):** Single 4-byte edit at `PT_LOAD[3]` file offset `0x450734`:
  - Before: `08 10 45 bd` (`bd451008` — `ldr s8, [x0, #0x510]`)
  - After: `1f 20 03 d5` (`d503201f` — `nop`)
- **Verified no double-dimming:** Across the entire binary, `RenderEngine` reads **only** `whitePointNits` (`+0x578`) via `0x2b1a84` (`str s0, [sp, #0x13c]`). `dimmingRatio` (`+0x57c`) is read only at `0x43eb74` for HWC `DEVICE` composition.
- **Resulting patched SHA-256:** `fde0d35fb0897eeb76cf938a6d1ff0b8c29ca8ddda5637f0edc07534df76a9a3`.

---

## Known Caveats

1. **Widevine L1 DRM surfaces with `SF tx 1008`:** Forcing `CLIENT` composition (`disableHWC=1`) during `HBM_HDR` prevents hardware-protected (`FLAG_SECURE` / L1) video overlays from composing on `GPU_TARGET`. Unprotected HDR10 (NextPlayer, local files), MotionCam Pro, Lightroom, and Google Photos Ultra HDR are unaffected.
2. **Power Saving Mode (`allowInLowPowerMode`):** `DisplayDeviceConfig` defaults to disabling HBM boost in Battery Saver mode. Turning Power Saving Mode off restores HDR boost. (An optional `<allowInLowPowerMode>true</allowInLowPowerMode>` tag can be added inside `<highBrightnessMode>` if desired.)
3. **Re-finding `0x450734` after an OxygenOS OTA:**
   - `customize.sh` safely aborts on any SHA-256 or byte mismatch.
   - To relocate the instruction in a new `/system/bin/surfaceflinger`:
     1. Find the `ADRP+ADD` xref for `"whitePointNits"` in `.rodata` to confirm `LayerFECompositionState::whitePointNits` (`+0x578`) and `dimmingRatio` (`+0x57c`).
     2. Find the `ADRP+ADD` xref for `"sdrWhitePointNits"` to confirm `OutputCompositionState::displayBrightnessNits` (`+0x510`) and `sdrWhitePointNits` (`+0x514`).
     3. Scan `.text` for `STR S?, [Xn, #0x578]` (`0xbd000000 | ((0x578/4) << 10)`).
     4. In that function, locate the `ldr s8, [x0, #0x514]` followed shortly by `ldrb w8, [x20, #0x4c4]` and the erroneous `ldr s8, [x0, #0x510]` overwrite right before `fdiv s0, s8, s0`.
     5. Verify its file offset via ELF `PT_LOAD` headers and update `EXPECTED_SF_SHA256` and `PATCH_OFFSET_DEC` in `customize.sh`.
