#!/bin/bash
# 决定这次要做什么，写进 GITHUB_OUTPUT。mode 是 nothing、rehearse（试打包）、release（新版本）或 renew（续期）。
# 发过的版本记在 .github/shipped.tsv，一行一次：时间、版本、构建号、提交、到期日。由 release.yml 的“记下这一次”写。
set -euo pipefail
team=$(tr -d '[:space:]' < .github/apple-team)
[[ $team =~ ^[A-Z0-9]{10}$ ]] || { echo '::error::.github/apple-team 里要写十位团队编号，还没有就写十个 0'; exit 1; }
ref=$GITHUB_SHA
mode=nothing
if [ "$team" = 0000000000 ]; then
  [ "$EVENT" = schedule ] || mode=rehearse
elif [ "$EVENT" = workflow_dispatch ]; then
  [ "$GITHUB_REF" = refs/heads/main ] || { echo '::error::只从 main 发布'; exit 1; }
  mode=release
elif [ -s .github/shipped.tsv ]; then
  IFS=$'\t' read -r at _ _ shipped _ < <(tail -1 .github/shipped.tsv)
  # 一版能用 90 天。满 35 天就续，每周看一次，前几次没成也还来得及。
  [ $(($(date +%s) - $(date -d "$at" +%s))) -lt $((35 * 86400)) ] || { mode=renew; ref=$shipped; }
fi
version=$(git show "$ref:project.yml" | sed -n 's/^ *MARKETING_VERSION: *"\([0-9.]*\)".*/\1/p' | head -1)
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo '::error::project.yml 里没有读到 MARKETING_VERSION'; exit 1; }
notes='内容没有变化，只是重新打了一次包，可以再用 90 天。'
if [ $mode = release ]; then
  notes=$(V=$version perl -ne 'if (/^## \[(.*?)\]/) { $on = $1 eq $ENV{V}; next } print if $on' CHANGELOG.md)
  [ -n "${notes//[[:space:]]/}" ] || { echo "::error::CHANGELOG.md 里还没有 [$version] 这一条"; exit 1; }
fi
{
  printf 'mode=%s\nref=%s\nteam=%s\nversion=%s\nbuild=%s\n' $mode "$ref" "$team" "$version" "$BUILD"
  printf 'notes<<说明到此为止\n%s\n说明到此为止\n' "$notes"
} >> "$GITHUB_OUTPUT"
case $mode in
  nothing) say='今天不用做什么。' ;;
  rehearse) say="还没有苹果开发者账号，这次只试着打包 $version，不上传。" ;;
  release) say="准备发布 $version（$BUILD）。打包好以后，请主人在这个页面点 Review deployments 同意。" ;;
  renew) say="手机上的 $version 该续期了，用同一份代码重新打包上传（$BUILD）。" ;;
esac
echo "$say" >> "$GITHUB_STEP_SUMMARY"
