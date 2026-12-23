# OPD2403 Native HDR Stack (`v1.0.1`)

True AOSP HDR luminance separation and SDR UI dimming on the **OnePlus Pad 2 (`OPD2403` / `OP5DAAL1`)** running **OxygenOS `16.0.1.301`**.

This release contains **zero stock OS binaries or unmodified OS files**. The KernelSU Next / Magisk module patches your tablet's own QDCM calibration JSON and `surfaceflinger` binary cleanly at install time using pure POSIX shell tools.

---

## What This Unlocks

- **Adobe Lightroom HDR Edit & Preview** (`RGBA16161616F_UBWC`, `V0_SCRGB_LINEAR`) with clean highlights, midtones, and shadows.
- **Google Photos Ultra HDR** (`RANGE_EXTENDED` gainmap JPEGs).
- **MotionCam Pro `ST.2084` / `HLG`** live HDR viewfinder.
- **HDR10 Video Playback** (NextPlayer, ExoPlayer, etc.) with real backlight separation (`displayBrightnessNits > sdrWhitePointNits`).
- **Proper SDR UI Dimming** (`whitePointNits = sdrWhitePointNits` instead of blowing out highlights 5×).
- **Orientation & Recents Consistency** across portrait, landscape, and Recents.

---

## Prerequisites

- **Device:** OnePlus Pad 2 (`OPD2403` / `OP5DAAL1`)
- **Firmware:** OxygenOS `16.0.1.301(EX01)`
- **Panel (tested):** Only the CSOT-Novatek panel (`Dual_dsi_csot_nt36532_video_mode_panel_with_DSC`, display ID `4630946941668558211`) is tested. If you have another panel revision or OxygenOS build, please open a GitHub issue with your `dumpsys display` output and `/system/bin/surfaceflinger` SHA-256.
- **Root:** KernelSU Next with **`meta-overlayfs`** (or Magisk)
- **Xposed:** Zygisk + **LSPosed** (for `AospHdrBridge-v1.2.apk`)

---

## Installation & Factory-Reset Restore Checklist

1. **Flash the module:**
   - Download `OPD2403-Native-HDR-v1.0.1.zip` from the **GitHub Releases** page (verify against `SHA256SUMS.txt`).
   - Open **KernelSU Next Manager** (or Magisk) → **Modules** → **Install** → select `OPD2403-Native-HDR-v1.0.1.zip`.
   - *Re-flashing note:* If re-flashing over an active install, disable or remove the module and reboot first so `customize.sh` reads the unpatched stock `surfaceflinger` binary.
   - Confirm the installer prints:
     - `Device verified: model=OPD2403 device=OP5DAAL1`
     - `QDCM JSON patched cleanly.`
     - `SurfaceFlinger patched cleanly at 0x450734 (bd451008 -> d503201f nop).`
   - Do **not** ignore an OTA-mismatch abort — `customize.sh` aborts safely if your `surfaceflinger` SHA-256 differs from `f1984589d29680a091abc38626b7f29a0deec098f9ad47186b7570fd8137092f`.
2. **Install `AospHdrBridge`:**
   - Download `AospHdrBridge-v1.2.apk` from the **GitHub Releases** page and install it.
   - Open **LSPosed Manager** → **Modules** → enable **AospHdrBridge** → scope it **ONLY** to **System Framework (`android`)**.
3. **Reboot.**
4. *(Optional extras)* Run as root after reboot:
   - `su -c 'sh extras/apply-audio-sharpness.sh'` — disables per-app sharpness saturation jumps and `com.oplus.audio.effectcenter`. (Also includes a commented template for Bluetooth-only 5.1 Spatializer.)
   - `su -c 'sh extras/enable-lightroom-hdr.sh'` — unlocks Adobe Lightroom's `lrma.gpu.supported.key` HDR edit gate.
5. **Verify:**
   - Idle `dumpsys SurfaceFlinger` shows `displayBrightnessNits == sdrWhitePointNits`, `dimmingRatio=1.000000`.
   - `logcat -d -s AospHdrBridge` shows `v1.2 hooks installed cleanly for OPD2403`.

---

## Uninstall & Emergency Recovery

- **Normal uninstall:**
  1. Disable or remove **OPD2403 Native HDR Stack** in KernelSU Next / Magisk.
  2. Disable or uninstall `com.local.aosphdrbridge` in LSPosed / Android settings.
  3. Reboot.
- **Emergency recovery (bootloop / bad OTA):**
  - Hold **Volume Down** for **5 seconds** during boot to enter **KernelSU Safe Mode**, which disables all modules automatically. Then remove `opd2403_display_hdr_config` in KernelSU Manager.
- **Undo optional extras:**
  - `su -c 'settings put secure customize_resolution_display_sharpness_switch 1 && pm enable com.oplus.audio.effectcenter'`
  - Lightroom prefs rollback command is printed by `extras/enable-lightroom-hdr.sh` (backup saved to `/data/local/tmp/`).

---

## FAQ

**What is the best brightness slider setting for HDR?**
Around **~70% (~170 nits SDR)**. On the CSOT-Novatek panel (`846` nits max), `170` nits SDR gives a full `~5.0×` boost right up to the panel ceiling (`170 × 5.0 ≈ 850` nits) without wasting headroom or crushing indoor comfort.

**Why does Adobe Lightroom cap at `+2.3 EV` (`5.0×`) while PQ HDR10 video reaches `8.0×`?**
The `DisplayDeviceConfig` `sdrHdrRatioMap` allows up to **`8.0×`** at `≤ 100` nits SDR (used by PQ/HDR10 video players). Adobe Lightroom independently clamps its own display headroom request (`desiredHdrSdrRatio`) to **`5.0×` (`+2.3 EV`)** regardless of the panel map.

**Why do Lightroom UI buttons look brighter than the photo's white?**
`VRI[LoupeActivity]` (the UI chrome layer) is `RGBA_8888_UBWC` with `dataspace = 0x188a0000` (`RANGE_EXTENDED`) and `desiredHdrSdrRatio = 5.0`, so stock AOSP scales it to `displayBrightnessNits` (`dimmingRatio = 1.0`). The photo layer (`SurfaceView[LoupeActivity]`, `RGBA16161616F_UBWC`, `V0_SCRGB_LINEAR`) is scaled accurately by `sdrWhitePointNits / displayBrightnessNits` (no double-dimming).
