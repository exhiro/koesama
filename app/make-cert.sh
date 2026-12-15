#!/bin/zsh
# haas2me.app の署名に使う、自作の証明書を1つ作る（この Mac の中だけで使うもの）。
# これで署名すると、アプリを作り直しても Mac からは同じアプリに見えるので、
# マイクとアクセシビリティの許可を入れ直さずに済む。
#   ./app/make-cert.sh        ログインキーチェーンに「haas2me local signing」を作る（1回だけ）
# 消すとき: 「キーチェーンアクセス」で「haas2me local signing」を検索して、証明書と秘密鍵を削除する。
set -euo pipefail
name="haas2me local signing"
if security find-identity -p codesigning | grep -q "$name"; then
    echo "もうあります: $name"
    exit 0
fi
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cat > "$work/cert.cnf" <<CNF
[req]
distinguished_name=dn
x509_extensions=v3
prompt=no
[dn]
CN=$name
[v3]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
CNF
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -keyout "$work/key.pem" -out "$work/cert.pem" -config "$work/cert.cnf" 2> /dev/null
pass="$(/usr/bin/openssl rand -hex 12)"
/usr/bin/openssl pkcs12 -export -inkey "$work/key.pem" -in "$work/cert.pem" -name "$name" \
    -out "$work/id.p12" -passout "pass:$pass"
# 秘密鍵は codesign だけが使えるようにして取り込む
security import "$work/id.p12" -k "$HOME/Library/Keychains/login.keychain-db" -P "$pass" -T /usr/bin/codesign
echo "作りました: $name"
echo "次に ./app/make-app.sh を実行すると、この証明書で署名します。"
