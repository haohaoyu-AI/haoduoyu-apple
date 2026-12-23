#!/bin/bash
# 用正式证书签名，传到 App Store Connect，等苹果处理完。只在 testflight 环境里跑。
# 用法：RELEASE_KIT=… VERSION=… BUILD=… NOTES=… bash ship.sh <xcarchive>
# 仓库是公开的：证书、描述文件和签好名的包里都有主人的真名，所以这里不打印签名信息，也不把包传成附件。
set -euo pipefail
umask 077
here=$(cd "$(dirname "$0")" && pwd)
work=$RUNNER_TEMP/ship; mkdir -p "$work"
ASC_WORK=$work
source "$here/asc.sh"
APP=xyz.haoduoyu.apple

/usr/bin/base64 -D <<< "$RELEASE_KIT" | tar -xzf - -C "$work"
kit() { sed -n "s/^$1=//p" "$work/kit.env"; }
team=$(kit TEAM_ID); ASC_KEY_ID=$(kit KEY_ID); ASC_ISSUER_ID=$(kit ISSUER_ID); ASC_KEY=$work/AuthKey_$ASC_KEY_ID.p8
/usr/bin/openssl x509 -inform DER -in "$work/dist.cer" -out "$work/dist.pem"
owner=$(/usr/bin/openssl x509 -in "$work/dist.pem" -noout -subject -nameopt multiline,utf8,-esc_msb | sed -n 's/^ *organizationName *= *//p')
for secret in "$ASC_KEY_ID" "$ASC_ISSUER_ID" "$owner"; do [ -z "$secret" ] || echo "::add-mask::$secret"; done

echo '::group::装上证书和描述文件'
keychain=$work/release.keychain-db
password=$(/usr/bin/openssl rand -hex 24)
security create-keychain -p "$password" "$keychain"
security set-keychain-settings -lut 21600 "$keychain"
security unlock-keychain -p "$password" "$keychain"
# p12 用系统自带的 openssl 当场做，新版 openssl 默认的加密方式钥匙串不一定认。
/usr/bin/openssl pkcs12 -export -inkey "$work/dist.key" -in "$work/dist.pem" -out "$work/dist.p12" -passout "pass:$password"
security import "$work/dist.p12" -k "$keychain" -P "$password" -T /usr/bin/codesign -T /usr/bin/security > /dev/null
# 少了 codesign: 这一项，签名时会弹一个没人能点的窗口，任务一直卡到超时。
security set-key-partition-list -S apple-tool:,apple:,codesign: -k "$password" "$keychain" > /dev/null
# shellcheck disable=SC2046 # 每个钥匙串是一个参数
security list-keychains -d user -s "$keychain" $(security list-keychains -d user | tr -d '"')
security find-identity -v -p codesigning "$keychain" | grep 'Apple Distribution' > /dev/null || { echo '::error::证书不能用，可能过期了，请重新运行 prepare-signing.sh'; exit 1; }
install_profile() {
  local uuid folder
  uuid=$(security cms -D -i "$work/$1.mobileprovision" | plutil -extract UUID raw -)
  for folder in "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles" "$HOME/Library/MobileDevice/Provisioning Profiles"; do
    mkdir -p "$folder"; cp "$work/$1.mobileprovision" "$folder/$uuid.mobileprovision"
  done
  printf '%s' "$uuid"
}
app_profile=$(install_profile app); widgets_profile=$(install_profile widgets)
echo '::endgroup::'

echo '正在签名'
cat > "$work/export.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>app-store-connect</string>
<key>destination</key><string>export</string>
<key>teamID</key><string>$team</string>
<key>signingStyle</key><string>manual</string>
<key>signingCertificate</key><string>Apple Distribution</string>
<key>provisioningProfiles</key><dict>
<key>$APP</key><string>$app_profile</string>
<key>$APP.widgets</key><string>$widgets_profile</string>
</dict>
<key>manageAppVersionAndBuildNumber</key><false/>
<key>uploadSymbols</key><true/>
</dict></plist>
PLIST
# Homebrew 的 rsync 排在前面时，导出会失败，所以把系统目录放到最前。
if ! PATH="/usr/bin:$PATH" xcodebuild -exportArchive -archivePath "$1" -exportPath "$work/export" -exportOptionsPlist "$work/export.plist" > "$work/export.log" 2>&1; then
  grep -E 'error:|warning:' "$work/export.log" | tail -20; echo '::error::签名没成功'; exit 1
fi
ipa=$(find "$work/export" -name '*.ipa' | head -1)
unzip -q "$ipa" -d "$work/check"
for bundle in "$work"/check/Payload/*.app "$work"/check/Payload/*.app/PlugIns/*.appex; do
  codesign --verify --strict "$bundle"
  rights=$(codesign -d --entitlements - --xml "$bundle" 2> /dev/null | plutil -convert json -o - -)
  if [[ $bundle = *.app ]]; then grep -q '"beta-reports-active":true' <<< "$rights" || { echo '::error::描述文件不能用于 TestFlight'; exit 1; }; fi
  if grep -q '"get-task-allow":true' <<< "$rights"; then echo '::error::签成了调试版'; exit 1; fi
  grep -q "\"$team\.$APP" <<< "$rights" || { echo '::error::签名和团队编号对不上'; exit 1; }
  grep -q '"group.xyz.haoduoyu.apple"' <<< "$rights" || { echo '::error::签好的包里没有 App 小组的权限'; exit 1; }
done

app_id=$(asc GET "/v1/apps?filter[bundleId]=$APP&limit=200" | ID=$APP json 'join "", map { $_->{id} } grep { $_->{attributes}{bundleId} eq $ENV{ID} } @{$d->{data}}')
[ -n "$app_id" ] || { echo '::error::App Store Connect 里还没有这个 App，请先在网页上“新建 App”'; exit 1; }

echo '正在上传'
# 同一个构建号重传时，上一次失败的记录还在，要认得出哪些是旧的。
uploads="/v1/apps/$app_id/buildUploads?filter[cfBundleShortVersionString]=$VERSION&filter[cfBundleVersion]=$BUILD&filter[platform]=IOS&include=build&limit=50"
old=$(asc GET "$uploads" | json 'join " ", map { $_->{id} } grep { $_->{attributes}{state}{state} eq "FAILED" } @{$d->{data}}')
# altool 有过“报错了却返回成功”，也有过“先报错再重试成功”。所以它的话只拿来决定等多久，到底收没收到直接问苹果。
API_PRIVATE_KEYS_DIR=$work xcrun altool --upload-package "$ipa" --platform ios --apple-id "$app_id" --bundle-id "$APP" \
  --bundle-version "$BUILD" --bundle-short-version-string "$VERSION" --api-key "$ASC_KEY_ID" --api-issuer "$ASC_ISSUER_ID" > "$work/upload.log" 2>&1 || true
grep -E 'ERROR|UPLOAD|Delivery' "$work/upload.log" || true
if grep -q 'UPLOAD SUCCEEDED' "$work/upload.log"; then tries=80; else tries=10; fi

echo '等苹果处理'
build=''
for _ in $(seq 1 $tries); do
  sleep "${PAUSE:-30}"
  asc GET "$uploads" | OLD=$old json '
    my ($upload) = grep { index($ENV{OLD}, $_->{id}) < 0 } @{$d->{data}} or return "{}";
    my $id = $upload->{relationships}{build}{data}{id} // "";
    my ($build) = grep { $_->{id} eq $id } @{$d->{included} || []};
    JSON::PP->new->encode({%{$upload->{attributes}{state}}, build => $id, expires => substr $build->{attributes}{expirationDate} // "", 0, 10})
  ' > "$work/state.json" || continue
  case $(json '$d->{state}' < "$work/state.json") in
    FAILED) json 'join "", map { "::error::$_->{code} $_->{description}\n" } @{$d->{errors}}' < "$work/state.json"; exit 1 ;;
    COMPLETE) build=$(json '$d->{build}' < "$work/state.json"); [ -z "$build" ] || break ;;
  esac
done
[ -n "$build" ] || { echo '::error::苹果那边没有收到，或者一直没有处理完。去 App Store Connect 的 TestFlight 页看一眼'; exit 1; }
json 'join "", map { "::warning::$_->{code} $_->{description}\n" } @{$d->{warnings} || []}' < "$work/state.json"
echo "expires=$(json '$d->{expires}' < "$work/state.json")" >> "$GITHUB_OUTPUT"
echo "certificate=$(kit EXPIRES)" >> "$GITHUB_OUTPUT"

groups=$(asc GET "/v1/apps/$app_id/betaGroups?limit=200" | json 'scalar grep { $_->{attributes}{isInternalGroup} && $_->{attributes}{hasAccessToAllBuilds} } @{$d->{data}}') || groups=unknown
[ "$groups" != 0 ] || echo '::warning::TestFlight 里还没有打开自动分发的内部小组，手机上不会出现新版本'

# “测试内容”写给主人看。写不上不影响安装，所以失败也不算这次没成。
{
  old=$(asc GET "/v1/builds/$build/betaBuildLocalizations" | json 'join "", map { $_->{id} } grep { $_->{attributes}{locale} eq "zh-Hans" } @{$d->{data}}')
  if [ -n "$old" ]; then method=PATCH path=/$old; else method=POST path=; fi
  OLD=$old BUILD_ID=$build perl -MJSON::PP -e 'my %e = %ENV; utf8::decode($_) for values %e;
    my $data = {type => "betaBuildLocalizations", attributes => {whatsNew => substr $e{NOTES}, 0, 4000}};
    if ($e{OLD}) { $data->{id} = $e{OLD} } else { $data->{attributes}{locale} = "zh-Hans"; $data->{relationships}{build}{data} = {type => "builds", id => $e{BUILD_ID}} }
    print encode_json {data => $data}' > "$work/body.json"
  asc $method "/v1/betaBuildLocalizations$path" "$work/body.json" > /dev/null
} || echo '::warning::更新说明没写上，不影响安装'
