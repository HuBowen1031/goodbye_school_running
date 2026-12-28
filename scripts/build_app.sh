#!/usr/bin/env bash
# ══════════════════════════════════════════════════════════════
#  build_app.sh —— 把 SwiftPM 构建产物组装成可双击的 VRun.app
#
#  为什么需要这个脚本
#    `swift build` 产出的是**裸可执行文件**。没有 app 包就没有
#    Info.plist、没有 bundle identifier，macOS 会因此：
#      · 不给它 Dock 图标
#      · 不给它正常的 activation policy（窗口无法正常置前，
#        AXRaise / set frontmost 全部静默失败）
#      · 不给它菜单栏身份
#    这些症状很容易被误判成「GUI 代码写坏了」，其实是**壳还没装**。
#
#  用法
#    scripts/build_app.sh                # 构建 + 组装 + 打开
#    scripts/build_app.sh --no-open      # 只构建，不打开
#    scripts/build_app.sh --debug        # debug 配置（默认 release）
#    scripts/build_app.sh --out ~/Desktop   # 指定输出位置
#
#  产物
#    $OUT/VRun.app
#      Contents/Info.plist
#      Contents/MacOS/VRunApp          ← SwiftPM 的可执行文件
#      Contents/Resources/AppIcon.icns
#      Contents/Resources/repo/         侧车源码和脚本副本，仍使用本机 conda
#    --archive 同时在输出目录生成 VRun.zip
# ══════════════════════════════════════════════════════════════

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

# ── 可调参数 ─────────────────────────────────────────────────
OPEN_APP=1
ARCHIVE=0
CONFIG="release"
# ⚠️ 默认输出到 /tmp：本项目位于 FileProvider 同步目录（~/Documents），
#    iCloud 会往产物里注入 com.apple.FinderInfo，导致 codesign 报
#    「resource fork, Finder information, or similar detritus not allowed」。
#    治标 xattr -cr 会被再次写回，正解是**别在同步目录里组装**。
OUT="/tmp/vrun-dist"
BUNDLE_ID="com.vrun.app"
VERSION="1.1.0"
BUILD_N="8"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --no-open) OPEN_APP=0; shift ;;
        --archive) ARCHIVE=1; shift ;;
        --debug)   CONFIG="debug"; shift ;;
        --out)     OUT="$2"; shift 2 ;;
        -h|--help) sed -n '2,25p' "${BASH_SOURCE[0]}"; exit 0 ;;
        *) echo "未知参数：$1（用 --help 看用法）" >&2; exit 2 ;;
    esac
done

# ── 环境 ────────────────────────────────────────────────────
# ⚠️ 解释器路径**绝不硬编码**（findings.md F7）：侧车自己会用
#    resolve_python.sh 解析，这里只需保证它可执行。
[[ -x "$REPO_ROOT/scripts/resolve_python.sh" ]] || {
    echo "✗ scripts/resolve_python.sh 不可执行" >&2; exit 1; }

# Xcode 不在默认位置时用 DEVELOPER_DIR，不碰 sudo xcode-select（works.md §6 M0）
if [[ -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
fi

SCRATCH="/tmp/vrun-swift"          # 同理：构建目录也要离开 ~/Documents
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
DEST="$OUT/VRun.app"
if [[ -e "$DEST" || -L "$DEST" ]]; then
    old_id="$(plutil -extract CFBundleIdentifier raw "$DEST/Contents/Info.plist" 2>/dev/null || true)"
    [[ ! -L "$DEST" && "$old_id" == "$BUNDLE_ID" ]] || {
        echo "✗ 输出位置已有其它文件，请换用 --out 指定目录" >&2; exit 1; }
fi
STAGE="$(mktemp -d "$OUT/.vrun-build.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/VRun.app"

# ── 1. 构建 ─────────────────────────────────────────────────
echo "▸ 构建（${CONFIG}）…"
swift build -c "$CONFIG" --scratch-path "$SCRATCH" \
    --package-path "$REPO_ROOT/app/VRun"

BIN="$(swift build -c "$CONFIG" --scratch-path "$SCRATCH" \
        --package-path "$REPO_ROOT/app/VRun" --show-bin-path)/VRunApp"
[[ -x "$BIN" ]] || { echo "✗ 找不到可执行文件：$BIN" >&2; exit 1; }

# ── 2. 组装 ─────────────────────────────────────────────────
echo "▸ 组装 $DEST …"
RES="$APP/Contents/Resources"
mkdir -p "$APP/Contents/MacOS" "$RES/repo/src/vrun" "$RES/repo/scripts" "$STAGE/AppIcon.iconset"
cp -X "$BIN" "$APP/Contents/MacOS/VRunApp"
# 只复制运行必需的文件，避免打包个人坐标、缓存和仓库绝对路径。
cp -X src/vrun/*.py "$RES/repo/src/vrun/"
cp -X scripts/resolve_python.sh scripts/panic-clear.sh "$RES/repo/scripts/"
if [[ -f dist/VRunHelper.apk ]]; then
    mkdir -p "$RES/repo/dist"
    cp -X dist/VRunHelper.apk "$RES/repo/dist/"
fi
cp -X LICENSE "$RES/"
swift scripts/app_icon.swift "$STAGE/AppIcon.iconset"
iconutil -c icns "$STAGE/AppIcon.iconset" -o "$RES/AppIcon.icns"

# ── 3. Info.plist ───────────────────────────────────────────
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
  "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>                 <string>VRun</string>
    <key>CFBundleDisplayName</key>          <string>VRun</string>
    <key>CFBundleExecutable</key>           <string>VRunApp</string>
    <key>CFBundleIconFile</key>             <string>AppIcon.icns</string>
    <key>CFBundleIdentifier</key>           <string>${BUNDLE_ID}</string>
    <key>CFBundlePackageType</key>          <string>APPL</string>
    <key>CFBundleShortVersionString</key>   <string>${VERSION}</string>
    <key>CFBundleVersion</key>              <string>${BUILD_N}</string>
    <key>LSMinimumSystemVersion</key>       <string>26.0</string>
    <key>NSHighResolutionCapable</key>      <true/>
    <key>NSHumanReadableCopyright</key>    <string>仅用于自有设备的定位测试</string>
    <!-- 不设 LSUIElement：有 Dock 图标、能正常置前，是我们要的行为 -->
</dict>
</plist>
PLIST

# ── 4. 签名 ─────────────────────────────────────────────────
# 免 sudo 的 ad-hoc 签名即可（works.md §6 M0：不需要开发者证书）
echo "▸ ad-hoc 签名…"
plutil -lint "$APP/Contents/Info.plist"
codesign --force --deep --sign - "$APP" 2>&1 | sed 's/^/  /'

codesign --verify --strict "$APP"
# 完成校验后再替换同一应用的旧构建。
if [[ -d "$DEST" ]]; then mv "$DEST" "$STAGE/previous.app"; fi
if ! mv "$APP" "$DEST"; then
    if [[ -d "$STAGE/previous.app" ]]; then mv "$STAGE/previous.app" "$DEST"; fi
    exit 1
fi
APP="$DEST"
if [[ $ARCHIVE -eq 1 ]]; then
    ditto -c -k --keepParent "$APP" "$STAGE/VRun.zip"
    mv "$STAGE/VRun.zip" "$OUT/VRun.zip"
    echo "✓ 压缩包：$OUT/VRun.zip"
fi

# ── 5. 打开 ─────────────────────────────────────────────────
echo "✓ 完成：$APP"
if [[ $OPEN_APP -eq 1 ]]; then
    echo "▸ 启动…"
    open "$APP"
fi
