#!/bin/bash
# 仓库是公开的。沿用安卓和桌面仓库的做法：截图哪怕是假数据，也加密以后才离开这台机器，绝不退回去传原图。
# 这里只有公钥，解开要用主人电脑上的私钥。用法：seal-screenshots.sh <名字>
set -euo pipefail
shopt -s nullglob
pictures=(artifacts/*.png)
if [ ${#pictures[@]} -eq 0 ]; then echo '没有截图'; exit 0; fi
tar -czf "$RUNNER_TEMP/screens.tar.gz" "${pictures[@]}"
openssl cms -encrypt -binary -aes-256-cbc -in "$RUNNER_TEMP/screens.tar.gz" -outform DER \
  -out artifacts/screens.tar.gz.cms .github/screenshots-reader.crt
rm "${pictures[@]}"
# 附件要登录才能下载，所以加密后的截图另存一份到 refs/ci-screens/。它不是分支，网页上看不见，看完就删。
work=$(mktemp -d)
cp artifacts/screens.tar.gz.cms "$work"
cd "$work"
git init -q
git add .
git -c user.name=CI -c user.email=ci@users.noreply.github.com commit -q -m "加密截图"
git push -q "https://x-access-token:$GITHUB_TOKEN@github.com/$GITHUB_REPOSITORY.git" \
  "HEAD:refs/ci-screens/$GITHUB_RUN_ID-$GITHUB_RUN_ATTEMPT-$1"
echo '截图已加密'
