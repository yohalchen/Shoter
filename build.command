#!/bin/bash
# Shoter 构建入口（P2–P4 一次性交付）（可重复运行）：
# 解包 update.tar.gz（如有）-> 保留已选 DEVELOPMENT_TEAM -> xcodegen 生成工程
# -> Debug 构建（Automatic 签名，绝不退回 ad-hoc）-> 签名校验
# -> 构建成功才安装到 /Applications/Shoter.app -> DEBUG 演示开关截图验收。
# 不联网下载任何东西，不删除用户文件（仅覆盖本项目自己的构建产物与已安装的 Shoter.app）。
cd "$(dirname "$0")" || exit 1
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

if [ -f update.tar.gz ]; then
  tar --exclude='./build.command' --exclude='build.command' -xzf update.tar.gz || exit 1
  rm -f update.tar.gz
  chmod +x run.command build.command 2>/dev/null
fi

mkdir -p screenshots
LOG="build-log.txt"
: > "$LOG"
exec > >(tee -a "$LOG") 2>&1

echo "=== Shoter 0.4.1 build $(date) ==="
xcodebuild -version || true

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "MISSING_XCODEGEN"
  exit 2
fi
xcodegen --version

# 重新生成工程前，先从现有 pbxproj 提取已在 Xcode GUI 选好的 Team，避免再生丢 Team。
# xcodegen 再生会把 pbxproj 里的 Team 清空，所以提取到的 Team 同时持久化到本地
# .development-team（不进源码包、不打印具体值），后续运行从这里恢复。
TEAM=""
if [ -f Shoter.xcodeproj/project.pbxproj ]; then
  TEAM=$(grep -m1 'DEVELOPMENT_TEAM = ' Shoter.xcodeproj/project.pbxproj | sed -E 's/.*DEVELOPMENT_TEAM = "?([^";]*)"?;.*/\1/' | tr -d ' ')
fi
if [ -z "$TEAM" ] && [ -f .development-team ]; then
  TEAM=$(tr -d ' \n' < .development-team)
fi
if [ -n "$TEAM" ]; then
  printf '%s\n' "$TEAM" > .development-team
  echo "TEAM_PRESERVED=yes"
else
  echo "TEAM_PRESERVED=no"
fi

echo "--- xcodegen generate ---"
xcodegen generate || { echo "XCODEGEN_FAILED"; exit 3; }

if [ -z "$TEAM" ]; then
  echo "TEAM_NOT_SELECTED"
  echo "尚未选择 Personal Team。已打开 Xcode 工程：请在 Shoter target 的 Signing & Capabilities 里勾选 Automatically manage signing 并选择 Team，然后重跑 run.command。"
  open Shoter.xcodeproj || true
  exit 10
fi

# 安装前核实：/Applications/Shoter.app 若存在且不是本脚本上次安装的，停下不覆盖。
if [ -d /Applications/Shoter.app ] && [ ! -f .installed-by-build ]; then
  echo "EXISTING_APP_FOUND"
  echo "/Applications/Shoter.app 已存在且不是本构建脚本安装的，已停下，未覆盖。"
  exit 11
fi

echo "--- xcodebuild Debug (Automatic signing) ---"
rm -rf build
xcodebuild build -project Shoter.xcodeproj -scheme Shoter -configuration Debug \
  -derivedDataPath "$PWD/build/DerivedData" \
  -allowProvisioningUpdates \
  CODE_SIGN_STYLE=Automatic DEVELOPMENT_TEAM="$TEAM"
BUILD_STATUS=$?
echo "BUILD_STATUS=$BUILD_STATUS"
if [ "$BUILD_STATUS" -ne 0 ]; then
  echo "BUILD_FAILED"
  exit 4
fi

APP="$PWD/build/DerivedData/Build/Products/Debug/Shoter.app"
if [ ! -d "$APP" ]; then echo "APP_NOT_FOUND"; exit 5; fi

echo "--- codesign check (identity type + bundle id only) ---"
codesign -dv --verbose=2 "$APP" 2>&1 | grep -E '^(Identifier|Authority)=' | sed -E 's/^(Authority=[^:]*):.*/\1/' || true
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist" 2>/dev/null)
echo "BUNDLE_ID=$BUNDLE_ID"
if [ "$BUNDLE_ID" != "com.local.shoter" ]; then echo "BUNDLE_ID_MISMATCH"; exit 6; fi
codesign --verify --deep --strict "$APP" && echo "CODESIGN_VERIFY=ok" || { echo "CODESIGN_VERIFY=failed; 未安装"; exit 8; }

echo "--- install to /Applications/Shoter.app ---"
pkill -x Shoter 2>/dev/null || true
sleep 1
rm -rf /Applications/Shoter.app
ditto "$APP" /Applications/Shoter.app || { echo "INSTALL_FAILED"; exit 7; }
touch .installed-by-build
echo "INSTALLED=/Applications/Shoter.app"

echo "--- DEBUG demo screenshots ---"
shot() {
  name="$1"; shift
  pkill -x Shoter 2>/dev/null || true
  sleep 1
  open -a /Applications/Shoter.app --args "$@"
  sleep 3
  screencapture -x "screenshots/$name.png" && echo "SCREENSHOT_OK $name" || echo "SCREENSHOT_FAILED $name"
  ls -l "screenshots/$name.png" 2>/dev/null || true
}
shot demo-card --demo-card
shot demo-card-hover --demo-card-hover
shot demo-editor --demo-editor
shot demo-editor-colors --demo-editor-colors
shot demo-editor-crop --demo-editor-crop
shot demo-pin --demo-pin
shot demo-history --demo-history
shot settings-general --settings-tab=general
shot settings-shortcuts --settings-tab=shortcuts
shot settings-advanced --settings-tab=advanced
shot permissions --open-permissions
shot demo-menu --demo-menu

echo "--- self-test ---"
pkill -x Shoter 2>/dev/null || true
sleep 1
SELF_LOG="$HOME/Library/Application Support/Shoter/self-test.log"
rm -f "$SELF_LOG"
open -a /Applications/Shoter.app --args --self-test
for _ in $(seq 1 60); do
  [ -f "$SELF_LOG" ] && break
  sleep 1
done
if [ -f "$SELF_LOG" ]; then
  echo "SELF_TEST_LOG_BEGIN"
  cat "$SELF_LOG"
  echo "SELF_TEST_LOG_END"
  cp "$SELF_LOG" screenshots/self-test.log || true
else
  echo "SELF_TEST_LOG_MISSING"
fi

pkill -x Shoter 2>/dev/null || true
sleep 1
open -a /Applications/Shoter.app
echo "LAUNCHED_NORMAL=yes"
echo "BUILD_OK"
echo "=== done $(date) ==="
