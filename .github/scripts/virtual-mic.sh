#!/bin/bash
# 云端机器没有麦克风。装一块虚拟声卡（BlackHole），电脑放什么，模拟器的麦克风就听见什么。
# 还在摸底：每一步看到什么都打印出来，哪里不成也接着往下走，一轮就把后面的问题都看清楚。
set -uo pipefail
export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1
card='BlackHole 2ch'
tone="${RUNNER_TEMP:?}/tone.wav"
step() { echo; echo "==== $1（第 $SECONDS 秒）"; }
# 云端的 Mac 没有 timeout 这个命令。卡住的话到点就停，不拖着整个任务。
within() { perl -e 'alarm shift; exec @ARGV' "$@"; }

step '装之前：缺哪些工具，有哪些声音设备'
for tool in SwitchAudioSource sox ffmpeg; do command -v "$tool" || echo "没有 $tool"; done
csrutil status
ls /Library/Audio/Plug-Ins/HAL
within 60 system_profiler SPAudioDataType

step '麦克风权限给了谁'
sqlite3 "$HOME/Library/Application Support/com.apple.TCC/TCC.db" "select client, auth_value from access where service = 'kTCCServiceMicrophone'"

step '装工具'
brew install --quiet switchaudio-osx sox
step '装声卡'
brew install --quiet blackhole-2ch
ls /Library/Audio/Plug-Ins/HAL
echo '重开声音服务以前看得到的设备：'
within 60 SwitchAudioSource -a

step '重开声音服务'
pgrep -l coreaudiod
sudo killall coreaudiod
for try in $(seq 60); do
  if within 60 SwitchAudioSource -a | grep "$card" > /dev/null; then echo "第 $try 次看到了声卡"; break; fi
  sleep 1
done
pgrep -l coreaudiod
within 60 SwitchAudioSource -a

step '切到声卡'
SwitchAudioSource -t input -s "$card"
SwitchAudioSource -t output -s "$card"
echo "现在的输入：$(SwitchAudioSource -c -t input)，输出：$(SwitchAudioSource -c -t output)"
osascript -e 'get volume settings'
within 60 system_profiler SPAudioDataType

step '合成一段 440 赫兹的声音'
sox -n -r 48000 -c 2 "$tone" synth 900 sine 440 vol 0.5
ls -l "$tone"

step '电脑自己放、自己听，先不管模拟器'
afplay "$tone" &
player=$!
sleep 2
within 40 sox -t coreaudio "$card" "$RUNNER_TEMP/heard.wav" trim 0 5
echo "录音命令的退出码：$?"
kill "$player"
sox "$RUNNER_TEMP/heard.wav" -n stat 2>&1

step '交给走查'
echo "HDY_LOOPBACK=$tone" >> "$GITHUB_ENV"
