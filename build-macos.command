#!/bin/bash
# ZJ 定制：macOS 双击打包脚本。
# 本地没有 updater 签名私钥，所以这里关闭 updater 产物，只生成 .app 和 .dmg。
set -euo pipefail

cd "$(dirname "$0")"

# Finder 双击时 PATH 通常比终端里短，补齐常见安装位置。
export PATH="$HOME/.asdf/shims:$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$HOME/.cargo/bin:$PATH"
export NODE_OPTIONS="--max-old-space-size=4096"

pause() {
  echo
  read -r -n 1 -s -p "按任意键关闭窗口…" || true
  echo
}

on_exit() {
  status=$?
  if [ "$status" -ne 0 ]; then
    echo
    echo "打包失败（退出码 $status）。请查看上面的错误信息。"
    pause
  fi
}
trap on_exit EXIT

if ! command -v pnpm >/dev/null 2>&1; then
  echo "找不到 pnpm。请先安装 Node.js 和 pnpm，然后重新双击本脚本。"
  exit 1
fi

if [ ! -d node_modules ]; then
  echo "首次运行，正在安装前端依赖…"
  pnpm install --frozen-lockfile
fi

# 系统服务是独立版本：拉取上游代码后 Cargo.toml 里的 clash_verge_service_ipc
# 版本可能已经升级，但 src-tauri/resources 下的服务二进制不会随 git 更新
# （该目录被 .gitignore 忽略）。继续用旧二进制安装，会一直提示
# "Service helper version or protocol mismatch"。
SERVICE_VERSION="$(sed -nE 's/^clash_verge_service_ipc[[:space:]]*=.*version[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' src-tauri/Cargo.toml | head -n 1)"
SERVICE_STAMP="node_modules/.verge/.zj-service-version"
NEED_PREBUILD=0

if [ -z "$(find src-tauri/sidecar -maxdepth 1 -name 'verge-mihomo-*' -print -quit 2>/dev/null)" ]; then
  NEED_PREBUILD=1
elif [ -n "$SERVICE_VERSION" ] && {
  [ ! -x src-tauri/resources/clash-verge-service ] ||
    [ ! -f "$SERVICE_STAMP" ] ||
    [ "$(cat "$SERVICE_STAMP")" != "$SERVICE_VERSION" ]
}; then
  NEED_PREBUILD=1
fi

if [ "$NEED_PREBUILD" -eq 1 ]; then
  echo "正在准备平台资源（Mihomo 核心 / 系统服务 ${SERVICE_VERSION:-未知版本}）…"
  pnpm prebuild
  if [ -n "$SERVICE_VERSION" ]; then
    mkdir -p "$(dirname "$SERVICE_STAMP")"
    printf '%s\n' "$SERVICE_VERSION" > "$SERVICE_STAMP"
  fi
fi

echo "开始打包 Clash Verge（首次编译可能需要较长时间）…"
echo

pnpm tauri build --config '{"bundle":{"createUpdaterArtifacts":false}}'

APP_DIR="$(pwd)/target/release/bundle/macos"
DMG_DIR="$(pwd)/target/release/bundle/dmg"

echo
echo "打包完成。产物："
find "$APP_DIR" -maxdepth 1 -name '*.app' -print 2>/dev/null || true
find "$DMG_DIR" -maxdepth 1 -name '*.dmg' -print 2>/dev/null || true

open "$APP_DIR" 2>/dev/null || true
[ -d "$DMG_DIR" ] && open "$DMG_DIR" 2>/dev/null || true
pause
