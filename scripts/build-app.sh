#!/usr/bin/env bash
set -euo pipefail

# 构建 macOS 原生 .app 与 .dmg 安装包
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="敲屏提醒"
BIN_NAME="KnockReminder"
BUNDLE_ID="com.jsp.knockreminder"
VERSION="${1:-0.2.0}"
ARCH="${2:-$(uname -m)}"

DIST_DIR="$ROOT_DIR/dist"
APP_DIR="$DIST_DIR/${APP_NAME}.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RES_DIR="$CONTENTS_DIR/Resources"

echo "==> 编译 Release 版本 ($ARCH)..."
cd "$ROOT_DIR"
if [[ "$ARCH" == "universal" ]]; then
  swift build ${SWIFT_BUILD_FLAGS:-} -c release --arch arm64 --arch x86_64
  BUILD_BIN="$ROOT_DIR/.build/apple/Products/Release/$BIN_NAME"
  RESOURCE_BUNDLE="$ROOT_DIR/.build/apple/Products/Release/${BIN_NAME}_${BIN_NAME}.bundle"
else
  swift build ${SWIFT_BUILD_FLAGS:-} -c release
  BUILD_BIN="$(swift build ${SWIFT_BUILD_FLAGS:-} -c release --show-bin-path)/$BIN_NAME"
  RESOURCE_BUNDLE="$(swift build ${SWIFT_BUILD_FLAGS:-} -c release --show-bin-path)/${BIN_NAME}_${BIN_NAME}.bundle"
fi

echo "==> 组装 ${APP_NAME}.app..."
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RES_DIR"

cp "$BUILD_BIN" "$MACOS_DIR/$BIN_NAME"
chmod +x "$MACOS_DIR/$BIN_NAME"

# 复制 SwiftPM 资源包（避免重复拷贝一份 3MB 精灵图）
if [[ -d "$RESOURCE_BUNDLE" ]]; then
  cp -R "$RESOURCE_BUNDLE" "$RES_DIR/"
else
  cp -R "$ROOT_DIR/Sources/KnockReminder/Resources/"* "$RES_DIR/"
fi
# 将应用图标放到 Contents/Resources/AppIcon.icns 供 Finder 与 Dock 加载
if [[ -f "$ROOT_DIR/Sources/KnockReminder/Resources/AppIcon.icns" ]]; then
  cp "$ROOT_DIR/Sources/KnockReminder/Resources/AppIcon.icns" "$RES_DIR/AppIcon.icns"
fi

# 生成 Info.plist
cat > "$CONTENTS_DIR/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleDisplayName</key>
  <string>${APP_NAME}</string>
  <key>CFBundleExecutable</key>
  <string>${BIN_NAME}</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>${BUNDLE_ID}</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>${APP_NAME}</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${VERSION}</string>
  <key>CFBundleVersion</key>
  <string>${VERSION}</string>
  <key>LSApplicationCategoryType</key>
  <string>public.app-category.productivity</string>
  <key>LSMinimumSystemVersion</key>
  <string>13.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
EOF

# 使用 ad-hoc 签名，避免在 Apple Silicon 上直接无法启动
codesign --force --deep --sign - "$APP_DIR"

# 打包 DMG
DMG_NAME="knock-reminder-macos-${VERSION}-${ARCH}.dmg"
DMG_PATH="$DIST_DIR/$DMG_NAME"
STAGING_DIR="$DIST_DIR/dmg-staging"

echo "==> 生成 ${DMG_NAME}..."
rm -rf "$STAGING_DIR" "$DMG_PATH"
mkdir -p "$STAGING_DIR"
cp -R "$APP_DIR" "$STAGING_DIR/"
ln -s /Applications "$STAGING_DIR/Applications"

hdiutil create -volname "$APP_NAME" -srcfolder "$STAGING_DIR" -ov -format UDZO "$DMG_PATH" >/dev/null
rm -rf "$STAGING_DIR"

echo "==> 构建完成:"
echo "    App: $APP_DIR"
echo "    DMG: $DMG_PATH"
ls -lh "$DMG_PATH"
