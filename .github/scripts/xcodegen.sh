#!/bin/bash
# 取 XcodeGen 官方发布的成品，核对校验码，再生成工程。用 brew 装的话，Intel 机器上要现编译十来分钟。
set -euo pipefail
version=2.49.1
sum=85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b
tools=${RUNNER_TEMP:?}/xcodegen-$version
curl -fsSL --retry 3 --max-time 120 -o "$tools.zip" "https://github.com/yonaskolb/XcodeGen/releases/download/$version/xcodegen.zip"
echo "$sum  $tools.zip" | shasum -a 256 -c -
unzip -q -o "$tools.zip" -d "$tools"
"$(find "$tools" -type f -path '*/bin/xcodegen' | head -1)" generate
