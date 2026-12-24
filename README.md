# OnePlus Pad 2 (OPD2403) Native HDR Fix

The OnePlus Pad 2 display can hit around 846 nits, but OxygenOS leaves HDR broken or locked out in most apps. This mod fixes the missing display configs and unlocks proper system-wide HDR without bundling any proprietary OxygenOS binaries.

## What works

- **Adobe Lightroom:** HDR editing and preview with accurate highlights, midtones, and shadows.
- **Google Photos and OnePlus Photos:** Ultra HDR gainmap viewing.
- **MotionCam Pro:** Live ST.2084 and HLG HDR viewfinder.
- **Local HDR10 video:** NextPlayer and ExoPlayer HDR10 playback with real backlight boost.
- **Dimmed UI:** Your notification shade and normal UI stay at your slider brightness instead of blasting at max brightness when HDR turns on.
- **Consistent orientations:** Portrait, horizontal, and Recents look identical.

## Compatibility

| Item | Status |
| :--- | :--- |
| Device | OnePlus Pad 2 (`OPD2403` / `OP5DAAL1`) |
| Panel | CSOT-Novatek (`Dual_dsi_csot_nt36532_video_mode_panel_with_DSC`) |
| Tested builds | OxygenOS `16.0.1.301`, plus community offset for OxygenOS 17 (`f45f63e4...`) |
| Root | KernelSU Next with `meta-overlayfs`, or Magisk |
| Framework | Zygisk and LSPosed |

The installer checks your firmware and patches your device's own display files on install. If your build does not match, it stops safely instead of causing a bootloop. If that happens, open an issue with the build ID and `surfaceflinger` SHA-256 printed in the log.

## Install

1. Download `OPD2403-Native-HDR-v1.0.2.zip` and `AospHdrBridge-v1.2.apk` from [Releases](https://github.com/AMOLSHUKL/opd2403-native-hdr/releases).
2. Flash `OPD2403-Native-HDR-v1.0.2.zip` in KernelSU Next Manager or Magisk. If you are updating from an older install, disable the module and reboot first so the installer reads your stock `surfaceflinger`.
3. Install `AospHdrBridge-v1.2.apk`, enable it in LSPosed Manager, and scope it **only** to **System Framework (`android`)**.
4. Reboot.

Optional scripts in `extras/` can be run as root after reboot:
- `extras/enable-lightroom-hdr.sh` unlocks Adobe Lightroom's GPU HDR gate.
- `extras/apply-audio-sharpness.sh` disables per-app video sharpness saturation jumps and `com.oplus.audio.effectcenter`.

## Uninstall and recovery

- **Normal uninstall:** Remove the module in KernelSU Next or Magisk, disable `AospHdrBridge` in LSPosed, and reboot.
- **Bootloop recovery:** Hold **Volume Down for 5 seconds** during boot to trigger KernelSU Safe Mode, which disables all modules automatically.

## Quick FAQ

**Best brightness slider level for HDR?**
Around 45 percent (~170 nits SDR). That gives you comfortable normal brightness while leaving full 5x headroom up to the 846-nit panel ceiling. Pushing the slider to 100 percent leaves almost no headroom above SDR white.

**Why does Lightroom stop at +2.3 EV while HDR10 video goes higher?**
Lightroom requests a maximum 5x (+2.3 EV) display ratio on Android. HDR10 video players request higher ratios and can reach up to 8x (+3.0 EV) at lower slider levels.

**Any known caveats?**
Protected Widevine L1 HDR streams (such as Netflix) may not render properly while `AospHdrBridge` forces GPU composition during HDR. Local HDR10 files, Lightroom, Photos, and MotionCam Pro are unaffected.

For the full disassembly, XML schemas, and how to update offsets after an OTA, see [ARCHITECTURE.md](ARCHITECTURE.md).
