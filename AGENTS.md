# 给接手的 AI

苹果版从 2026-12-24 起暂停。接着做之前，先读完这一页，再读 [README.md](README.md)。

主人不是工程师，也还没有 iPhone 和 Mac。用大白话中文跟主人说话，一切靠云端验证。

## 停在哪里

| 分支 | 里面是什么 | 验到哪一步 |
| --- | --- | --- |
| `main`（代码到 1d65600） | iPhone 版 1.0.0，Mac 版第一版 | 云端五项全过（run 51499471083）。从没发布过，也没在真的手机和电脑上装过 |
| `claude/widget-walk`（bb18616） | 让走查真的到桌面上点小组件 | 没合并。最后一轮（run 51530101994）iOS 27 全过，iOS 26 没过，见下面第 2 条 |
| `claude/determined-hopper-v0c8me`（代码到 560219a） | 让走查真的用上麦克风那段代码 | 云端五项全过（run 51575667238），两台 iOS 的 `10-microphone` 都真的走了、过了。合并要主人决定，见下面第 1 条 |

另外三条分支（`claude/ios-1.0`、`claude/mac-1.0`、`claude/minimal-shell`）的内容都已经在 `main` 里。

## 没做完的

1. **真麦克风那一步走查（`10-microphone`）：云端做完了，剩下的要真手机。** 改动在 `claude/determined-hopper-v0c8me` 上。
   - **原来为什么没走：** 云端机器上没有 `SwitchAudioSource` 和 `sox`，准备那一步每次都失败，又标了 `continue-on-error`，所以少了一步也是绿的。现在 `.github/scripts/virtual-mic.sh` 把缺的装齐，`sudo killall coreaudiod` 以后就认得出声卡，不用重启。装不上，整项任务就算没过。
   - **怎么算过：** 开头电脑还没出声的那一截不算；平稳的时候，断音不超过 2%；切到后台和回来的那几秒，各允许缺 2 秒以内。
   - **最后一轮的数字：** 平稳的时候两台都是 0 处毛病。切换的时候，iOS 26 切走时有 1 秒没声或音高不对，回来没毛病；iOS 27 切走时 1 秒，回来时 1.4 秒。
   - **真手机要查：** 切走和回来那一下，声音缺不缺。之前一轮让电脑同时录一份对照，同一刻大多也断了，另有一遍切换时一处毛病都没有，所以推断是云端机器卡，没在真手机上证实。
   - **不太稳：** 机器特别卡的时候，这一步以前没过过。再碰上，先看 `check.log` 里“麦克风录到的”那一行，别急着放宽标准。
   - 同一轮里，标了“试验”的 `12-home-screen` 两台都没过，任务照样是绿的。修它的改动在 `claude/widget-walk` 上。
2. **iOS 走查偶尔停在登录框。** run 51530101994 的 iOS 26：`9-signed-out` 里退出再登回来，下一步 `11-today` 重开 App，却要重新登录。还没查。可能的原因（没验证）：网页引擎要等 App 退到后台才把登录凭证写进磁盘，`check.mjs` 只在 `1-login` 走完时先退到后台再关，`9-signed-out` 走完是直接关掉的。
3. **发布到 iPhone。** 要主人先注册苹果开发者，照 [docs/装到iPhone.md](docs/装到iPhone.md) 做。`.github/apple-team` 里现在是十个 0，填上团队编号以前，`release.yml` 只试打包，不上传。
4. **Mac 版没有安装包。** `release.yml` 只管 iPhone。Mac 上还没做的功能在 README 里列着。
5. **小尾巴。** `Core/Today/Today.swift` 里的设备名，在 Mac 上也写着“苹果手机”。

## 怎么验

- 不用 Mac，也不用装 Swift。推到自己的分支，GitHub 就自动跑 `verify.yml`；只改 `.md` 不会跑。
- 反复试的时候，提交说明里写 `[走查 10-microphone]`，就只走这一步和它之前必须走的几步。这样的一轮永远不算通过，最后一次提交不要带。
- ARM 的机器经常排队 15 分钟就被取消。等整轮结束，再 `gh api -X POST repos/haohaoyu-AI/haoduoyu-apple/actions/runs/<编号>/rerun-failed-jobs`。
- 每项任务的日志和结果存在隐藏引用 `refs/ci/<编号>-<第几次>-<名字>-<结果>` 里，用 `git ls-remote` 看得到，`git fetch` 取得下来。
- **别只看绿灯。** 标了“试验”的步骤没过也是绿的。打开 `artifacts/result.json`，看步骤齐不齐、是不是都通过。
- 截图是加密的，只有主人的电脑解得开。要看就看文字结果和日志。

## 隔久了，先查这些

- GitHub 的 Mac 机器会换系统、换 Xcode，`verify.yml` 里写着具体的机器和版本。动手之前，先把 `main` 原样重跑一遍，看还过不过。
- 走查用的网站是 haoduoyu-web 的固定版本，版本号在 `verify.yml` 里。网站改版以后，App 要点的按钮可能不在了：iPhone 看 `App/iOS/Page/`，Mac 看 `App/macOS/PageRecorder.swift`。

## 规矩

- 开新分支做。不直接改 `main`，不强推。开合并请求、合并和发布都由主人决定。
- 证书、密钥、密码、令牌不进 Git，也不要让主人发过来。
- 测试只用假数据，不读写正式网站。
- 界面跟网站走，不另画一套。
- 注释和提交说明用大白话中文，照着已有的写。
- 没验证过的，不要说成做好了。
