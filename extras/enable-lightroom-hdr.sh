#!/system/bin/sh
# Optional: unlock Adobe Lightroom HDR edit/preview GPU gate (lrma.gpu.supported.key)
# Run as root: su -c 'sh enable-lightroom-hdr.sh'
set -eu

PKG="com.adobe.lrmobile"
PREF="/data/data/$PKG/shared_prefs/com.adobe.lrmobile.targetresponsesharedpref.xml"
BAK="/data/local/tmp/com.adobe.lrmobile.targetresponsesharedpref.xml.bak"

pm path "$PKG" >/dev/null 2>&1 || { echo "ERROR: $PKG is not installed."; exit 1; }
[ -f "$PREF" ] || { echo "ERROR: Prefs file not found: $PREF (launch Lightroom once first)."; exit 1; }

am force-stop "$PKG"

# Back up outside shared_prefs/
if [ ! -f "$BAK" ]; then
  cp -a "$PREF" "$BAK"
  echo "Backed up original prefs to $BAK"
else
  echo "Backup already exists at $BAK (leaving untouched)."
fi

# Capture original owner/group and SELinux context
OWNER="$(stat -c '%u:%g' "$PREF")"
CTX="$(ls -Z "$PREF" | awk '{print $1}')"

if grep -q 'name="lrma.gpu.supported.key">enabled<' "$PREF"; then
  echo "lrma.gpu.supported.key is already enabled."
else
  if grep -q 'name="lrma.gpu.supported.key"' "$PREF"; then
    sed -i 's|<string name="lrma.gpu.supported.key">[^<]*</string>|<string name="lrma.gpu.supported.key">enabled</string>|' "$PREF"
  else
    sed -i 's|</map>|    <string name="lrma.gpu.supported.key">enabled</string>\n</map>|' "$PREF"
  fi
  chown "$OWNER" "$PREF"
  chmod 0660 "$PREF"
  chcon "$CTX" "$PREF" 2>/dev/null || true
  echo "Enabled lrma.gpu.supported.key in $PREF"
fi

am force-stop "$PKG"
echo "Done. Rollback: su -c 'cp -a $BAK $PREF && am force-stop $PKG'"
