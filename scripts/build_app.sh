#!/bin/bash
# 编译 LookAndAnswer 并组装成可双击运行的 LookAndAnswer.app
# 用法：./scripts/build_app.sh
# 可选：SIGN_ID="Apple Development: xxx" ./scripts/build_app.sh
# 默认优先用本地固定证书 “LookAndAnswer Local Signer”（由 scripts/setup_local_signing.sh 创建）；
# 这样重新编译不会改变签名身份，macOS 的录屏授权（TCC）不会反复失效。
# 证书不在时退回 ad-hoc 签名（"-"）。
set -euo pipefail

cd "$(dirname "$0")/.."

APP_NAME="LookAndAnswer"
APP_DIR="dist/${APP_NAME}.app"

LOCAL_SIGN_ID="LookAndAnswer Local Signer"
if [[ -z "${SIGN_ID:-}" ]]; then
  if security find-certificate -c "${LOCAL_SIGN_ID}" "${HOME}/Library/Keychains/login.keychain-db" >/dev/null 2>&1; then
    SIGN_ID="${LOCAL_SIGN_ID}"
  else
    SIGN_ID="-"
  fi
fi

echo "==> swift build -c release"
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/${APP_NAME}"
if [[ ! -x "${BIN_PATH}" ]]; then
  echo "找不到编译产物：${BIN_PATH}" >&2
  exit 1
fi

echo "==> 组装 ${APP_DIR}"
rm -rf "${APP_DIR}"
mkdir -p "${APP_DIR}/Contents/MacOS" "${APP_DIR}/Contents/Resources"
cp "${BIN_PATH}" "${APP_DIR}/Contents/MacOS/${APP_NAME}"
cp "Resources/Info.plist" "${APP_DIR}/Contents/Info.plist"
printf 'APPL????' > "${APP_DIR}/Contents/PkgInfo"

echo "==> codesign（签名身份：${SIGN_ID}）"
codesign --force --sign "${SIGN_ID}" --identifier "com.lookandanswer.app" "${APP_DIR}"
codesign --verify --verbose "${APP_DIR}"

echo
echo "完成：${PWD}/${APP_DIR}"
echo "运行：open \"${APP_DIR}\""
if [[ "${SIGN_ID}" == "-" ]]; then
  echo "提示：当前是 ad-hoc 签名，重新编译后系统可能要求重新授权录屏权限。"
  echo "      运行 ./scripts/setup_local_signing.sh 生成固定签名证书后可避免反复授权。"
else
  echo "签名身份：${SIGN_ID}（固定证书，重新编译后录屏授权仍然有效）"
fi