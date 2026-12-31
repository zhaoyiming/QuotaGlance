#!/bin/bash
#
# 构建并安装到 /Applications，然后启动，方便直接测试。
#
# 复用 build.sh 的构建流程（默认 Release），安装时先退出正在运行的实例，
# 再整体替换 /Applications 下的应用，避免测试到旧版本。
#
# 用法：
#   ./scripts/install.sh                # Release 构建 + 安装 + 启动
#   CONFIGURATION=Debug ./scripts/install.sh
#   TEAM_ID=ABCDE12345 ./scripts/install.sh
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

APP_BUNDLE_NAME="QuotaGlance.app"
DEST="/Applications/$APP_BUNDLE_NAME"
LEGACY="/Applications/AIprogress.app"
BUNDLE_ID="io.github.zhaoyiming.AIprogress"

# 先构建，dist/ 里的产物由 build.sh 负责生成与清理扩展属性
"$ROOT/scripts/build.sh"

if [ ! -d "$ROOT/dist/$APP_BUNDLE_NAME" ]; then
  echo "构建产物不存在：$ROOT/dist/$APP_BUNDLE_NAME" >&2
  exit 1
fi

SOURCE="$ROOT/dist/$APP_BUNDLE_NAME"
if [[ -n "${NO_SIGN:-}" ]]; then
  echo "未签名构建仅用于本地验证。"
  exit 1
fi
codesign --verify --deep --strict "$SOURCE"
[[ "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$SOURCE/Contents/Info.plist")" == "$BUNDLE_ID" ]]
# Keep a single registered widget when upgrading from the former app name.
previous=""
for candidate in "$DEST" "$LEGACY"; do
  [[ -e "$candidate" || -L "$candidate" ]] || continue
  if [[ -L "$candidate" || "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$candidate/Contents/Info.plist" 2>/dev/null || true)" != "$BUNDLE_ID" ]]; then
    [[ "$candidate" == "$LEGACY" ]] && continue
    echo "目标位置已有其他应用或链接，取消安装。"
    exit 1
  fi
  if [[ -n "$previous" ]]; then
    echo "同时发现两份安装。请先移走旧版 AIprogress.app，再重新安装。"
    exit 1
  fi
  previous="$candidate"
done
if [[ -n "$previous" ]] && { pgrep -x AIprogress >/dev/null || pgrep -x QuotaGlance >/dev/null; }; then
  echo "请先退出 QuotaGlance 或旧版 AIprogress，再运行安装脚本。"
  exit 1
fi
stage="$(mktemp -d /Applications/.QuotaGlance.XXXXXX)"
ditto "$SOURCE" "$stage/$APP_BUNDLE_NAME"
codesign --verify --deep --strict "$stage/$APP_BUNDLE_NAME"
if [[ -n "$previous" ]]; then mv "$previous" "$stage/previous.app"; fi
if ! mv "$stage/$APP_BUNDLE_NAME" "$DEST"; then
  if [[ -d "$stage/previous.app" ]]; then mv "$stage/previous.app" "$previous"; fi
  exit 1
fi
if [[ -d "$stage/previous.app" ]]; then
  mv "$stage/previous.app" "$HOME/.Trash/$(basename "$previous" .app)-$(date +%s).app" || echo "上个版本保留在 $stage"
fi
rmdir "$stage" 2>/dev/null || true

# 刷新 LaunchServices 注册记录，解决 WidgetKit 扩展 bundleStubNotSupported 错误。
# 根因：LaunchServices DB 里同一个 bundle id 有多条 path 记录（/Applications 正式版、
# 仓库 dist 构建产物、已删除目录的历史记录），导致扩展产物 bundle stub 与 DB 对不上，
# chronod 日志报 WidgetKit.WidgetArchiver.ValidationError.bundleStubNotSupported，
# 时间线写不进缓存，小组件永远显示灰色占位骨架。
# 解决：注销非 /Applications 的记录 + 强制注册目标路径。
echo "==> 刷新 LaunchServices 注册"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister"
if [ -x "$LSREGISTER" ]; then
  # 注销仓库 dist 里的构建产物记录
  DIST_PATH="$ROOT/dist/$APP_BUNDLE_NAME"
  if [ -d "$DIST_PATH" ]; then
    echo "  注销 dist 产物：$DIST_PATH"
    "$LSREGISTER" -u "$DIST_PATH" 2>/dev/null || true
  fi

  # 强制注册 /Applications 下的目标
  echo "  强制注册：$DEST"
  "$LSREGISTER" -f "$DEST" 2>/dev/null || true
else
  echo "  警告：lsregister 不存在，跳过 LaunchServices 刷新"
fi

open "$DEST"
echo "已安装并启动：$DEST"
echo ""
echo "小组件没有刷新时，可移除后重新添加。"
