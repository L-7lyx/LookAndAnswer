#!/bin/bash
# 创建并导入一个固定的本地代码签名证书 “LookAndAnswer Local Signer”。
#
# 为什么需要它：
#   默认的 ad-hoc 签名（codesign -s -）每次重新编译都会生成新的 cdhash，
#   macOS 会把它当成“另一个新应用”，于是屏幕录制授权（TCC）和钥匙串授权都会反复失效。
#   换成一个固定的本地证书后，重新编译时签名身份不变，授权只需要做一次。
#
# 安全性：
#   - 证书只在生成它的这台电脑上生效，不是 Apple 开发者证书，不能给其他电脑分发应用；
#   - 私钥只进登录钥匙串，脚本不保存私钥和 p12；
#   - 可随时用下面的命令撤销：
#       security delete-certificate -c "LookAndAnswer Local Signer"
#
# 用法：./scripts/setup_local_signing.sh
set -euo pipefail

CERT_CN="LookAndAnswer Local Signer"
KEYCHAIN="${HOME}/Library/Keychains/login.keychain-db"

if security find-certificate -c "${CERT_CN}" "${KEYCHAIN}" >/dev/null 2>&1; then
  echo "已经存在签名证书：${CERT_CN}"
  exit 0
fi

TMP_DIR="$(mktemp -d)"
cleanup() { rm -rf "${TMP_DIR}"; }
trap cleanup EXIT

cat > "${TMP_DIR}/cnf" <<'EOF'
[req]
distinguished_name = dn
x509_extensions = v3_codesign
prompt = no
[dn]
CN = LookAndAnswer Local Signer
O = LookAndAnswer Local Dev
[v3_codesign]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF

openssl req -x509 -newkey rsa:2048 -nodes \
  -keyout "${TMP_DIR}/key.pem" -out "${TMP_DIR}/cert.pem" \
  -days 3650 -config "${TMP_DIR}/cnf" 2>/dev/null

P12_PASS="$(openssl rand -hex 12)"
openssl pkcs12 -export -out "${TMP_DIR}/ident.p12" \
  -inkey "${TMP_DIR}/key.pem" -in "${TMP_DIR}/cert.pem" \
  -passout "pass:${P12_PASS}" -name "${CERT_CN}" 2>/dev/null

# -T 让 codesign 使用私钥时不再弹钥匙串授权框
security import "${TMP_DIR}/ident.p12" -k "${KEYCHAIN}" -P "${P12_PASS}" \
  -T /usr/bin/codesign -T /usr/bin/security >/dev/null

echo "已创建并导入：${CERT_CN}"
echo "现在运行 ./scripts/build_app.sh 会自动使用它签名。"

# 说明：这个证书是自签的，不会出现在 `security find-identity -v`（“已验证”列表）里，
# 但 codesign 可以直接按名字使用；scripts/build_app.sh 用 find-certificate 判断它是否存在。