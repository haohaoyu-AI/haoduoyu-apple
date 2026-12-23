#!/bin/bash
# 给主人开一条 issue。同名的还开着，就在下面再留一句：每次留言 GitHub 都会发信，旧的没关也不会把新的压住。
# 用法：remind.sh <标题> <内容>
set -euo pipefail
number=$(gh issue list --repo "$GITHUB_REPOSITORY" --state open --limit 200 --json number,title |
  T=$1 jq -r '[.[] | select(.title == env.T) | .number][0] // empty')
if [ -n "$number" ]; then gh issue comment "$number" --repo "$GITHUB_REPOSITORY" --body "$2"; exit; fi
gh issue create --repo "$GITHUB_REPOSITORY" --assignee "$GITHUB_REPOSITORY_OWNER" --title "$1" --body "$2"
