# 和 App Store Connect 说话。先设好 ASC_KEY（.p8 文件）、ASC_KEY_ID、ASC_ISSUER_ID、ASC_WORK（临时文件夹），再 source。
# 只用 bash、curl、openssl、perl：Windows 的 Git Bash 和 GitHub 的 Mac 上都有。

b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }

# 苹果要的签名是 r 和 s 各 32 字节直接接起来，openssl 给的是 DER，中间要换一下。
asc_token() {
  local now head body
  now=$(date +%s)
  head=$(printf '{"alg":"ES256","kid":"%s","typ":"JWT"}' "$ASC_KEY_ID" | b64url)
  body=$(printf '{"iss":"%s","iat":%s,"exp":%s,"aud":"appstoreconnect-v1"}' "$ASC_ISSUER_ID" $((now - 30)) $((now + 900)) | b64url)
  printf '%s.%s.' "$head" "$body"
  printf '%s.%s' "$head" "$body" | openssl dgst -sha256 -sign "$ASC_KEY" | perl -0777 -e '
    binmode STDIN; binmode STDOUT; my $der = <STDIN>; my $at = 2;
    for (1, 2) {
      my $size = ord substr $der, $at + 1, 1; my $part = substr $der, $at + 2, $size;
      $part =~ s/^\0+//; print "\0" x (32 - length $part), $part; $at += 2 + $size;
    }' | b64url
}

# asc 方法 路径 [JSON 文件]：成功时把回答写到标准输出；失败时把苹果给的原因写到标准错误，返回 1。
asc() {
  local answer code
  answer=$(mktemp "$ASC_WORK/answer.XXXXXX")
  code=$(printf 'header = "Authorization: Bearer %s"\n' "$(asc_token)" | curl -sS --config - --globoff \
    --connect-timeout 15 --max-time 90 --retry 3 --retry-delay 5 -X "$1" -H 'Content-Type: application/json' \
    ${3:+--data-binary "@$3"} -o "$answer" -w '%{http_code}' "${ASC_BASE:-https://api.appstoreconnect.apple.com}$2") || code=000
  case $code in
    2??) cat "$answer" ;;
    *) echo "苹果没有接受：$1 ${2%%\?*}，回答 $code" >&2
       perl -MJSON::PP -0777 -ne 'binmode STDERR, ":utf8"; my $d = eval { decode_json $_ } or exit;
         print STDERR "  $_->{code}: $_->{detail}\n" for @{$d->{errors} || []}' "$answer"
       return 1 ;;
  esac
}

# json '表达式'：$d 是标准输入里的整份回答。
json() {
  E=$1 perl -MJSON::PP -0777 -ne 'BEGIN { binmode STDOUT, ":utf8"; $e = $ENV{E}; utf8::decode($e) }
    my $d = decode_json $_; my $v = eval $e; die $@ if $@; print $v // ""'
}
