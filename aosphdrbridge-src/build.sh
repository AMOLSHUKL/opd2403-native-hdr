#!/system/bin/sh
# Minimal build script for AospHdrBridge v1.2 (LSPosed module, scoped to 'android')
# Requirements: javac, d8, aapt2, apksigner, zipalign, XposedBridge API jar (XPOSED_JAR).
set -eu

DIR="$(cd "$(dirname "$0")" && pwd)"
OUT="$DIR/out"
XPOSED_JAR="${XPOSED_JAR:-$DIR/xposed-api-82.jar}"
FRAMEWORK_RES="${FRAMEWORK_RES:-/system/framework/framework-res.apk}"
KEYSTORE="${KEYSTORE:-$DIR/debug.keystore}"

[ -f "$XPOSED_JAR" ] || { echo "Set XPOSED_JAR to your XposedBridge API jar (not bundled)."; exit 1; }
rm -rf "$OUT"
mkdir -p "$OUT/stub" "$OUT/classes" "$OUT/dex" "$OUT/res_compiled"

# 1. Compile minimal compile-time stubs (NOT packaged into classes.dex)
javac -source 1.8 -target 1.8 -d "$OUT/stub" \
  "$DIR/stub/android/os/"*.java \
  "$DIR/stub/android/util/"*.java

# 2. Compile AospHdrBridge
javac -source 1.8 -target 1.8 -cp "$OUT/stub:$XPOSED_JAR" -d "$OUT/classes" \
  "$DIR/AospHdrBridge.java"

# 3. Dex only com/local/aosphdrbridge classes (zero stub leaks)
d8 --min-api 34 --output "$OUT/dex" \
  "$OUT/classes/com/local/aosphdrbridge/"*.class

# 4. Compile resources & link APK
aapt2 compile --dir "$DIR/res" -o "$OUT/res_compiled/res.zip"
aapt2 link --manifest "$DIR/AndroidManifest.xml" \
  -I "$FRAMEWORK_RES" \
  -A "$DIR/assets" \
  -o "$OUT/unsigned.apk" \
  "$OUT/res_compiled/res.zip"

# 5. Add classes.dex and align
(cd "$OUT/dex" && zip -uj "$OUT/unsigned.apk" classes.dex)
zipalign -f 4 "$OUT/unsigned.apk" "$OUT/aligned.apk"

# 6. Sign (generate debug keystore if missing)
if [ ! -f "$KEYSTORE" ]; then
  keytool -genkeypair -v -keystore "$KEYSTORE" -alias aosphdrbridge \
    -keyalg RSA -keysize 2048 -validity 10000 \
    -storepass android -keypass android -dname "CN=AospHdrBridge"
fi
apksigner sign --ks "$KEYSTORE" --ks-pass pass:android --key-pass pass:android \
  --out "$OUT/AospHdrBridge-v1.2.apk" "$OUT/aligned.apk"

echo "Built: $OUT/AospHdrBridge-v1.2.apk"
