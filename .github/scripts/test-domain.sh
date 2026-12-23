#!/bin/bash
# iPhone 上只有登记过的域名能用离线缓存，但 127.0.0.1 不受这条限制，用它测不出登记有没有生效。
# 所以 iPhone 模拟器改用 https://haoduoyu.test：.test 是保留域名，公网上不存在，这里把它指到本机。
# unlisted.test 没有登记，拿来做对照。证书当场做，只在这台用完即毁的云端机器上有效。
set -euo pipefail
mkdir -p certs
cd certs
cat > openssl.cnf <<'CNF'
[req]
distinguished_name = name
x509_extensions = ca
prompt = no
[name]
CN = Haoduoyu CI
[ca]
basicConstraints = critical, CA:TRUE
keyUsage = critical, keyCertSign, cRLSign
subjectKeyIdentifier = hash
[site]
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = DNS:haoduoyu.test, DNS:unlisted.test
CNF
openssl req -x509 -config openssl.cnf -newkey rsa:2048 -sha256 -nodes -days 7 -keyout ca.key -out ca.pem
openssl req -new -config openssl.cnf -newkey rsa:2048 -sha256 -nodes -keyout site.key -out site.csr -subj /CN=haoduoyu.test
openssl x509 -req -sha256 -in site.csr -CA ca.pem -CAkey ca.key -CAcreateserial -days 7 -extfile openssl.cnf -extensions site -out site.pem
openssl verify -CAfile ca.pem site.pem
echo '127.0.0.1 haoduoyu.test unlisted.test' | sudo tee -a /etc/hosts > /dev/null
sudo dscacheutil -flushcache
sudo killall -HUP mDNSResponder
