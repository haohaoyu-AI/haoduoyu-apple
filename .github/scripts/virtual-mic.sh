#!/bin/bash
# 云端机器没有麦克风。装一块虚拟声卡（BlackHole），电脑放什么，模拟器的麦克风就听见什么。
# 安装程序说要重启才生效，云端机器重启不了。把系统的声音服务重开一次，它就认得出来。
set -euo pipefail
export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1
card='BlackHole 2ch'
brew install --quiet switchaudio-osx
# 摸底用：电脑自己也录一份，和手机里的对照。
brew install --quiet sox
brew install --quiet blackhole-2ch
sudo killall coreaudiod
for _ in $(seq 30); do
  # 不用 grep -q：它一找到就走，前面那个命令会因为没人听而报错。
  if SwitchAudioSource -a | grep "$card" > /dev/null; then break; fi
  sleep 1
done
SwitchAudioSource -a
SwitchAudioSource -t input -s "$card"
SwitchAudioSource -t output -s "$card"
# 名字不对时它也不一定报错，再读一遍才算数。
[ "$(SwitchAudioSource -c -t input)" = "$card" ]
[ "$(SwitchAudioSource -c -t output)" = "$card" ]
echo HDY_LOOPBACK=yes >> "$GITHUB_ENV"
