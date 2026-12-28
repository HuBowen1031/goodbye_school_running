#!/bin/bash
# 用本机 Android SDK 离线构建测试用助手，不依赖 Gradle 或下载第三方库。
set -euo pipefail
cd "$(dirname "$0")/.."
sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}"
bt="$sdk/build-tools/${VRUN_BUILD_TOOLS:-35.0.0}"
jar="$sdk/platforms/android-35/android.jar"
export JAVA_HOME="${JAVA_HOME:-/Applications/Android Studio.app/Contents/jbr/Contents/Home}"
export PATH="$JAVA_HOME/bin:$PATH"
[[ -f "$jar" && -x "$bt/d8" ]] || { echo '需要 Android 35 SDK 和 Build Tools 35.0.0' >&2; exit 1; }
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p dist "$tmp/classes" "$tmp/dex"
"$bt/aapt2" link -I "$jar" --manifest android/AndroidManifest.xml -o "$tmp/raw.apk"
javac --release 8 -encoding UTF-8 -classpath "$jar" -d "$tmp/classes" android/*.java
"$bt/d8" --min-api 28 --lib "$jar" --output "$tmp/dex" "$tmp"/classes/org/vrun/helper/*.class
(cd "$tmp/dex" && zip -q -0 "$tmp/raw.apk" classes.dex)
"$bt/zipalign" -f 4 "$tmp/raw.apk" "$tmp/aligned.apk"
key="$HOME/.android/debug.keystore"
if [[ ! -f "$key" ]]; then
    mkdir -p "$HOME/.android"
    keytool -genkeypair -keystore "$key" -alias androiddebugkey -storepass android \
        -keypass android -keyalg RSA -keysize 2048 -validity 10000 -dname 'CN=Android Debug,O=Android,C=US'
fi
"$bt/apksigner" sign --ks "$key" --ks-key-alias androiddebugkey --ks-pass pass:android \
    --key-pass pass:android --out "$tmp/VRunHelper.apk" "$tmp/aligned.apk"
"$bt/apksigner" verify "$tmp/VRunHelper.apk"
cp -X "$tmp/VRunHelper.apk" dist/
echo "已构建并验证 dist/VRunHelper.apk"
