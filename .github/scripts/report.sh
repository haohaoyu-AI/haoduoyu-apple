#!/bin/bash
# 每个任务最后把结果交回来。用法：report.sh <名字> <success|failure|…>
# 仓库是公开的。截图沿用安卓和桌面仓库的做法：哪怕是假数据，也加密以后才离开这台机器，绝不退回去传原图。
# 这里只有公钥，解开要用主人电脑上的私钥。
# 附件和日志要登录才能下载，所以另存一份到 refs/ci/。它不是分支，网页上看不见，看完就删。
set -euo pipefail
shopt -s nullglob
mkdir -p artifacts
pictures=(artifacts/*.png)
if [ ${#pictures[@]} -gt 0 ]; then
  COPYFILE_DISABLE=1 tar --no-xattrs -czf "$RUNNER_TEMP/screens.tar.gz" "${pictures[@]}"
  openssl cms -encrypt -binary -aes-256-cbc -in "$RUNNER_TEMP/screens.tar.gz" -outform DER \
    -out artifacts/screens.tar.gz.cms .github/screenshots-reader.crt
  rm "${pictures[@]}"
fi
work=$(mktemp -d)
cp -R artifacts "$work/artifacts"
for log in *.log; do tail -c 400000 "$log" > "$work/$log"; done
echo "$2" > "$work/status"
cd "$work"
git init -q
git add .
git -c user.name=CI -c user.email=ci@users.noreply.github.com commit -q -m "$1 $2"
git push -q "https://x-access-token:$GITHUB_TOKEN@github.com/$GITHUB_REPOSITORY.git" \
  "HEAD:refs/ci/$GITHUB_RUN_ID-$GITHUB_RUN_ATTEMPT-$1-$2"
