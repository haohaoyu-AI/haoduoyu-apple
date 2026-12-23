#!/bin/bash
# 打包，并查一遍苹果上传时会拒收的地方。不需要任何钥匙，所以平时每次推送也跑它。
# 用法：TEAM=团队编号 BUILD=构建号 bash archive.sh <输出.xcarchive>
set -euo pipefail
archive=$1
app=$archive/Products/Applications/Haoduoyu.app
widgets=$app/PlugIns/HaoduoyuWidgets.appex

# 这里只做临时签名：把权限清单带进包里，正式签名在 ship.sh。完全不签的话，导出时 App 小组这类权限会丢。
xcodebuild archive -quiet -project Haoduoyu.xcodeproj -scheme Haoduoyu-iOS -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath release -archivePath "$archive" \
  CODE_SIGN_STYLE=Automatic CODE_SIGN_IDENTITY=- AD_HOC_CODE_SIGNING_ALLOWED=YES \
  DEVELOPMENT_TEAM="$TEAM" CURRENT_PROJECT_VERSION="$BUILD" HDY_BUILD_TIME="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

bad=0
fail() { echo "::error::$1"; bad=1; }
value() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Info.plist" 2> /dev/null || true; }
want() { local got; got=$(value "$1" "$2"); [ "$got" = "$3" ] || fail "$(basename "$1") 的 $2 应该是“$3”，现在是“$got”"; }

for bundle in "$app" "$widgets"; do
  [ -d "$bundle" ] || { fail "包里没有 $(basename "$bundle")"; continue; }
  want "$bundle" CFBundleVersion "$BUILD"
  want "$bundle" CFBundleShortVersionString "$(value "$app" CFBundleShortVersionString)"
  want "$bundle" MinimumOSVersion 26.0
  binary=$bundle/$(value "$bundle" CFBundleExecutable)
  [ "$(lipo -archs "$binary")" = arm64 ] || fail "$(basename "$bundle") 不是只有 arm64"
  [[ $(value "$bundle" DTPlatformVersion) =~ ^(2[6-9]|[3-9][0-9])\. ]] || fail '编译用的 SDK 低于 iOS 26，苹果不收'
  codesign -d --entitlements - --xml "$bundle" > "$archive/rights.plist" 2> /dev/null || true
  [ "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.application-groups:0' "$archive/rights.plist" 2> /dev/null)" = group.xyz.haoduoyu.apple ] ||
    fail "$(basename "$bundle") 里没带上 App 小组的权限"
  rm -f "$archive/rights.plist"

  # 代码里用到的这几类接口，隐私清单都要写明原因，漏写会被拒收。
  manifest=$bundle/PrivacyInfo.xcprivacy
  plutil -lint -s "$manifest" || { fail "$(basename "$bundle") 缺隐私清单"; continue; }
  used=$(nm -u -j "$binary"; nm -u -j "$binary" | xcrun swift-demangle --simplified; otool -v -s __TEXT __objc_methname "$binary" | sed 's/^[0-9a-f]* *//')
  declared=$(plutil -convert json -o - "$manifest")
  check() { # 类别、在代码里找什么
    if grep -Eq "$2" <<< "$used"; then
      grep -q "NSPrivacyAccessedAPICategory$1\"" <<< "$declared" || fail "$(basename "$bundle") 用到了 $1，隐私清单里没写"
    fi
  }
  check UserDefaults '^_OBJC_CLASS_\$_NSUserDefaults$|AppStorage\.'
  check FileTimestamp '^_(l|f)?stat(at|64)?$|^_f?getattrlist(at|bulk)?$|^_NSFile(Creation|Modification)Date$|^_NSURL(CreationDate|ContentModificationDate)Key$|^file(Creation|Modification)Date$|URLResourceValues\.(creationDate|contentModificationDate)'
  check SystemBootTime '^_mach_absolute_time$|^systemUptime$'
  check DiskSpace '^_f?stat(v)?fs(64)?$|^_NSFileSystem(Free)?Size$|^_NSURLVolume(Available|Total)Capacity|URLResourceValues\.volume(Available|Total)Capacity'
  check ActiveKeyboards '^activeInputModes$'
  if grep -q '^_OBJC_CLASS_\$_SFSpeechRecognizer$' <<< "$used"; then [ -n "$(value "$app" NSSpeechRecognitionUsageDescription)" ] || fail '用了旧的语音识别接口，却没写说明'; fi
done

want "$app" CFBundleIdentifier xyz.haoduoyu.apple
want "$widgets" CFBundleIdentifier xyz.haoduoyu.apple.widgets
want "$widgets" NSExtension:NSExtensionPointIdentifier com.apple.widgetkit-extension
want "$app" ITSAppUsesNonExemptEncryption false
want "$app" CFBundleIcons:CFBundlePrimaryIcon:CFBundleIconName AppIcon
want "$app" NSSupportsLiveActivities true
want "$app" WKAppBoundDomains:0 haoduoyu.xyz
[ -z "$(value "$app" WKAppBoundDomains:1)" ] || fail '正式版登记了别的域名'
[ -z "$(value "$app" NSAppTransportSecurity)" ] || fail '正式版不该放开 http'
[ -n "$(value "$app" NSMicrophoneUsageDescription)" ] || fail '缺麦克风说明'
[ -n "$(value "$app" UILaunchScreen)" ] || fail '缺启动画面'
[[ $(value "$app" HDYBuildTime) = 20*Z ]] || fail '没写进打包时间，App 算不出还能用几天'
if grep -Eq 'fetch|processing' <<< "$(value "$app" UIBackgroundModes)" && [ -z "$(value "$app" BGTaskSchedulerPermittedIdentifiers:0)" ]; then
  fail '后台任务没有登记名字，苹果会拒收'
fi
icon=App/iOS/Assets.xcassets/AppIcon.appiconset/light.png
[ "$(sips -g pixelWidth -g pixelHeight -g hasAlpha "$icon" | awk 'NR > 1 {print $2}' | xargs)" = '1024 1024 no' ] || fail '图标要 1024×1024，而且不能有透明通道'
exit $bad
