#!/bin/bash
# 第一次发布前运行一次，以后每年换证书再运行一次。在 Windows 上双击 prepare-signing.cmd，Mac 上在终端里运行。
# 它用主人从苹果网站下载的两把钥匙，登记 App 名字，做证书和描述文件，设好 TestFlight，最后把一行文字放进剪贴板，由主人贴进 GitHub。
# 证书的私钥在这台电脑上生成，除了那行文字，哪里也不留。
# 平时不用参数。给一个文件名，那行文字就写进文件，不进剪贴板。
set -euo pipefail
shopt -s inherit_errexit
umask 077
APP=xyz.haoduoyu.apple
WIDGETS=$APP.widgets
GROUP=group.$APP
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
ASC_WORK=$work
source "$here/asc.sh"

# 拖进来的路径带引号和反斜杠，这里整理一下。
ask_key() {
  local path
  read -r -p "$1" path
  path=${path//[\'\"]/}; path=${path%"${path##*[![:space:]]}"}
  if command -v cygpath > /dev/null; then path=$(cygpath -u "$path"); fi
  [[ $(basename "$path") =~ ^AuthKey_([A-Z0-9]+)\.p8$ && -f $path ]] || { echo '要的是苹果下载下来的 AuthKey_….p8 文件，名字不要改。' >&2; exit 1; }
  KEY_FILE=$path; KEY_ID=${BASH_REMATCH[1]}
}
ask_key '把第一把钥匙（管理）从下载文件夹拖到这个窗口里，按回车：'; ASC_KEY=$KEY_FILE; ASC_KEY_ID=$KEY_ID
ask_key '再把第二把钥匙（App 管理）拖进来，按回车：'; upload_key=$KEY_FILE; upload_id=$KEY_ID
read -r -p '粘贴 Issuer ID，按回车：' ASC_ISSUER_ID; ASC_ISSUER_ID=${ASC_ISSUER_ID//[[:space:]]/}
[ "$ASC_KEY_ID" != "$upload_id" ] || { echo '两次拖的是同一把。' >&2; exit 1; }

echo '1/5 登记 App 名字'
# 登记过就直接用。苹果的筛选是模糊的，要自己再比一次。
register() {
  local id
  id=$(asc GET "/v1/bundleIds?filter[identifier]=$1&limit=200" | ID=$1 json 'join "", map { $_->{id} } grep { $_->{attributes}{identifier} eq $ENV{ID} } @{$d->{data}}')
  if [ -z "$id" ]; then
    printf '{"data":{"type":"bundleIds","attributes":{"identifier":"%s","name":"%s","platform":"IOS"}}}' "$1" "$2" > "$work/body.json"
    id=$(asc POST /v1/bundleIds "$work/body.json" | json '$d->{data}{id}')
  fi
  printf '%s' "$id"
}
app_id=$(register "$APP" 'Haoduoyu')
widgets_id=$(register "$WIDGETS" 'Haoduoyu Widgets')

echo '2/5 网页上的两件事'
find_record() { asc GET "/v1/apps?filter[bundleId]=$APP&limit=200" | ID=$APP json 'join "", map { $_->{id} } grep { $_->{attributes}{bundleId} eq $ENV{ID} } @{$d->{data}}'; }
record=$(find_record)
if [ -z "$record" ]; then
  cat <<TEXT
现在去网页做两件事，这个窗口先别关，步骤看说明里的第 5 步：
  一、在开发者网站建一个 App 小组 $GROUP，再给 Haoduoyu 和 Haoduoyu Widgets 都选上它。
      Haoduoyu 还要多勾一项 Time Sensitive Notifications。
  二、在 App Store Connect 里“新建 App”，套装 ID 选 Haoduoyu。
TEXT
  while [ -z "$record" ]; do
    read -r -p '两件都做好了，回来按回车：'
    record=$(find_record)
    [ -n "$record" ] || echo '还没看到新建的 App，请再看一眼第二件。'
  done
fi

echo '3/5 做证书'
openssl genrsa -out "$work/dist.key" 2048 2> /dev/null
MSYS2_ARG_CONV_EXCL='*' openssl req -new -sha256 -key "$(cygpath -m "$work/dist.key" 2> /dev/null || echo "$work/dist.key")" \
  -subj '/CN=Haoduoyu Release' | tr -d '\r' > "$work/dist.csr"
perl -MJSON::PP -0777 -ne 'print encode_json {data => {type => "certificates", attributes => {certificateType => "DISTRIBUTION", csrContent => $_}}}' "$work/dist.csr" > "$work/csr.json"
if ! asc POST /v1/certificates "$work/csr.json" > "$work/certificate.json"; then
  # 这种证书一个账号只能有很少几张，满了就要先撤旧的。
  asc GET '/v1/certificates?filter[certificateType]=DISTRIBUTION&limit=200' > "$work/old.json"
  old=$(json 'join " ", map { $_->{id} } @{$d->{data}}' < "$work/old.json")
  [ -n "$old" ] || exit 1
  echo '账号里已经有这些发布证书：'
  json 'join "", map { "  $_->{attributes}{displayName}，" . substr($_->{attributes}{expirationDate}, 0, 10) . " 到期\n" } @{$d->{data}}' < "$work/old.json"
  echo '撤掉它们，手机上正在用的那一版也可能跟着失效，所以贴好新的那行文字以后，要马上发布一次。'
  read -r -p '要撤掉它们再继续，就输入“撤销”，按回车：' answer
  [ "$answer" = 撤销 ] || { echo '没有改动任何证书。'; exit 1; }
  for id in $old; do asc DELETE "/v1/certificates/$id" > /dev/null; done
  asc POST /v1/certificates "$work/csr.json" > "$work/certificate.json"
fi
json '$d->{data}{attributes}{certificateContent}' < "$work/certificate.json" | openssl base64 -d -A > "$work/dist.cer"
certificate=$(json '$d->{data}{id}' < "$work/certificate.json")
expires=$(json 'substr $d->{data}{attributes}{expirationDate}, 0, 10' < "$work/certificate.json")
team=$(openssl x509 -inform DER -in "$work/dist.cer" -noout -subject -nameopt multiline | sed -n 's/^ *organizationalUnitName *= *//p' | tr -d '\r' | head -1)
[[ $team =~ ^[A-Z0-9]{10}$ ]] || { echo '没有从证书里读到团队编号。' >&2; exit 1; }

echo '4/5 做描述文件'
# 描述文件跟着证书走。同名的旧文件先删掉再做新的，已经传上去的版本不受影响。
profile() { # App 名字的编号、描述文件的名字、存成什么
  local old
  for old in $(asc GET '/v1/profiles?filter[profileType]=IOS_APP_STORE&limit=200' | NAME=$2 json 'join " ", map { $_->{id} } grep { $_->{attributes}{name} eq $ENV{NAME} } @{$d->{data}}'); do
    asc DELETE "/v1/profiles/$old" > /dev/null
  done
  printf '{"data":{"type":"profiles","attributes":{"name":"%s","profileType":"IOS_APP_STORE"},"relationships":{"bundleId":{"data":{"type":"bundleIds","id":"%s"}},"certificates":{"data":[{"type":"certificates","id":"%s"}]}}}}' \
    "$2" "$1" "$certificate" > "$work/body.json"
  asc POST /v1/profiles "$work/body.json" | json '$d->{data}{attributes}{profileContent}' | openssl base64 -d -A > "$work/$3.mobileprovision"
}
has() { grep -aq "$2" "$work/$1.mobileprovision"; }
while :; do
  profile "$app_id" 'Haoduoyu App Store' app
  profile "$widgets_id" 'Haoduoyu Widgets App Store' widgets
  missing=''
  has app "<string>$GROUP</string>" || missing+=' [Haoduoyu 的 App Groups]'
  has app 'com.apple.developer.usernotifications.time-sensitive' || missing+=' [Haoduoyu 的 Time Sensitive Notifications]'
  has widgets "<string>$GROUP</string>" || missing+=' [Haoduoyu Widgets 的 App Groups]'
  [ -n "$missing" ] || break
  echo "开发者网站上还差：$missing"
  read -r -p '勾好、存好以后，回来按回车：'
done

echo '5/5 设好 TestFlight'
# 建一个自动收新版本的内部小组，把主人自己加进去。没成也不要紧，网页上点几下是一样的。
testflight() {
  local group owner
  asc GET "/v1/apps/$record/betaGroups?limit=200" > "$work/groups.json" || return 1
  group=$(json '(map { $_->{id} } grep { $_->{attributes}{isInternalGroup} && $_->{attributes}{hasAccessToAllBuilds} } @{$d->{data}})[0]' < "$work/groups.json") || return 1
  if [ -z "$group" ]; then
    printf '{"data":{"type":"betaGroups","attributes":{"name":"自己用","isInternalGroup":true,"hasAccessToAllBuilds":true},"relationships":{"app":{"data":{"type":"apps","id":"%s"}}}}}' "$record" > "$work/body.json"
    group=$(asc POST /v1/betaGroups "$work/body.json" | json '$d->{data}{id}') || return 1
  fi
  [ -z "$(asc GET "/v1/betaGroups/$group/betaTesters?limit=1" | json '$d->{data}[0]{id}')" ] || return 0
  asc GET '/v1/users?filter[roles]=ACCOUNT_HOLDER&limit=1' > "$work/owner.json" || return 1
  GROUP_ID=$group json 'my $a = $d->{data}[0]{attributes}; JSON::PP->new->utf8(0)->encode({data => {type => "betaTesters",
    attributes => {email => $a->{username}, firstName => $a->{firstName}, lastName => $a->{lastName}},
    relationships => {betaGroups => {data => [{type => "betaGroups", id => $ENV{GROUP_ID}}]}}}})' < "$work/owner.json" > "$work/body.json" || return 1
  asc POST /v1/betaTesters "$work/body.json" > /dev/null
}
testflight || echo '这一步没成，不要紧：照说明第 7 步在网页上点一下就行。'

cp "$upload_key" "$work/AuthKey_$upload_id.p8"
printf 'TEAM_ID=%s\nKEY_ID=%s\nISSUER_ID=%s\nEXPIRES=%s\n' "$team" "$upload_id" "$ASC_ISSUER_ID" "$expires" > "$work/kit.env"
tar -C "$work" -czf - kit.env dist.key dist.cer app.mobileprovision widgets.mobileprovision "AuthKey_$upload_id.p8" | openssl base64 -A > "$work/kit.txt"
size=$(wc -c < "$work/kit.txt")
[ "$size" -lt 48000 ] || { echo "那行文字太长（$size），GitHub 放不下。" >&2; exit 1; }

echo
echo "做好了。团队编号是 $team，这个可以发给助手，它不是秘密。证书 $expires 到期，到期前再运行一次。"
if [ $# -gt 0 ]; then cp "$work/kit.txt" "$1"; exit; fi
copy() { if command -v clip.exe > /dev/null; then clip.exe; else pbcopy; fi; }
while :; do
  copy < "$work/kit.txt"
  echo '那行文字已经复制好了。它是秘密，只贴进 GitHub 的 RELEASE_KIT，不要发给任何人，也不要发给助手。'
  read -r -p '贴好、保存以后，回来按回车。想再复制一次就输入 1：' again
  [ "$again" = 1 ] || break
done
printf ' ' | copy
read -r -p '下载文件夹里的两把钥匙没用了，要现在删掉吗？输入 y 删除：' answer
[ "$answer" != y ] || rm -f "$ASC_KEY" "$upload_key"
echo '最后一件事：回 App Store Connect 的“集成”页，把“管理”那把钥匙撤销。'
