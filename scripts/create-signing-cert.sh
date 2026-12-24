#!/usr/bin/env bash
# Creates a self-signed code signing certificate in the login keychain, once per Mac.
# build-mac.sh then signs every build with it, so macOS keeps the permissions across updates.
# It is not trusted by the system and only useful for signing on this Mac. To remove it, delete
# "Yuanshu Local Signing" in Keychain Access.
set -euo pipefail

NAME="Yuanshu Local Signing"
KEYCHAIN="$(security default-keychain -d user | sed -E 's/^ *"(.*)"$/\1/')"

if security find-identity -p codesigning "$KEYCHAIN" | grep -q "\"$NAME\""; then
  echo "签名证书已存在：$NAME"
  exit 0
fi

umask 077
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
PASSWORD="$(/usr/bin/openssl rand -hex 16)"

cat > "$WORK/cert.conf" <<CONF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CONF
/usr/bin/openssl req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes \
  -config "$WORK/cert.conf" -keyout "$WORK/key.pem" -out "$WORK/cert.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -name "$NAME" -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
  -out "$WORK/cert.p12" -passout "pass:$PASSWORD"
# Only codesign may use the key, and it cannot be exported again.
security import "$WORK/cert.p12" -k "$KEYCHAIN" -P "$PASSWORD" -x -T /usr/bin/codesign >/dev/null
echo "已创建签名证书：$NAME"
echo "第一次签名时系统会询问是否允许 codesign 使用密钥，请输入开机密码并点「始终允许」。"
