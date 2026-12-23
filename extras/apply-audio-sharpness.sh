#!/system/bin/sh
# Optional OPD2403 audio & sharpness tweaks (run as root: su -c 'sh apply-audio-sharpness.sh')
set -eu

# 1. Disable per-app display sharpness hook (prevents YouTube / video saturation jumps)
settings put secure customize_resolution_display_sharpness_switch 0
echo "Set customize_resolution_display_sharpness_switch=0 (rollback: set to 1)"

# 2. Disable Oplus audio effect center (restores natural speaker tuning)
pm disable-user --user 0 com.oplus.audio.effectcenter
echo "Disabled com.oplus.audio.effectcenter (rollback: pm enable com.oplus.audio.effectcenter)"

# 3. Optional Bluetooth-only 5.1 Spatializer (speaker stays off, BT A2DP enabled)
# Inspect current inventory:
#   su -c 'settings get secure audio_device_inventory'
# Set speaker spatialization level=0 and your Bluetooth A2DP headphones to level=1
# (replace <YOUR_BT_MAC> and keep your existing pipe-delimited entries intact):
#   su -c 'settings put secure audio_device_inventory "2,,0,0,0,2,0,0|4,,1,0,0,8,0,0|7,00:00:00:00:00:00,0,0,0,16,0,0|8,<YOUR_BT_MAC>,1,0,0,128,0,1"'
echo "Done. Reboot if audio routing has not refreshed."
