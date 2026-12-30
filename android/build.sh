#!/bin/sh
# Builds a debug-signed APK with the SDK tools only (no Gradle, no telemetry).
# Debian/Ubuntu: apt install default-jdk-headless aapt android-sdk-platform-23 dalvik-exchange zipalign apksigner
set -eu
cd "$(dirname "$0")"
JAR=${ANDROID_JAR:-/usr/lib/android-sdk/platforms/android-23/android.jar}
rm -rf build && mkdir -p build/classes
javac -Xlint:-options -source 8 -target 8 -bootclasspath "$JAR" -d build/classes src/io/spinup/*.java
dalvik-exchange --dex --min-sdk-version=26 --output=build/classes.dex build/classes
aapt package -f -M AndroidManifest.xml -A assets -I "$JAR" \
    --min-sdk-version 26 --target-sdk-version 34 --version-code 1 --version-name 0.1.0 \
    -F build/unsigned.apk
(cd build && aapt add unsigned.apk classes.dex >/dev/null)
zipalign -f 4 build/unsigned.apk build/aligned.apk
KS=${KEYSTORE:-debug.keystore}
[ -f "$KS" ] || keytool -genkeypair -keystore "$KS" -storepass android -keypass android \
    -alias debug -keyalg RSA -keysize 2048 -validity 10000 -dname CN=spinup-debug
apksigner sign --ks "$KS" --ks-pass pass:android --out build/spinup.apk build/aligned.apk
apksigner verify build/spinup.apk
echo "built android/build/spinup.apk"
