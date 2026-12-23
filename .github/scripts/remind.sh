#!/bin/bash
# 给主人开一条 issue，同名的还开着就不再开。用法：remind.sh <标题> <内容>
set -euo pipefail
titles=$(gh issue list --repo "$GITHUB_REPOSITORY" --state open --limit 200 --json title --jq '.[].title')
if grep -qxF "$1" <<< "$titles"; then echo '已经提醒过'; exit; fi
gh issue create --repo "$GITHUB_REPOSITORY" --assignee "$GITHUB_REPOSITORY_OWNER" --title "$1" --body "$2"
