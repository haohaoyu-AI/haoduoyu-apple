import AVKit
import UIKit
import WebKit

/// 网页和录音之间的接头。网页只说“要什么”，能不能做、算不算数都在这里判断。
/// 规矩和安卓版一致：先绑定现在是谁，对不上的一律不显示、不上传。
@MainActor
final class RecordingBridge: NSObject, WKScriptMessageHandler {
    private unowned let shell: WebShell
    private let store: TakeStore
    private let recorder: Recorder
    private let reminders: Reminders
    private let uploads: Uploads
    /// 登录没了、刚登录、待办变了、专注刚开始或停下，小组件也要知道。
    var signedOut: () -> Void = {}
    var signedIn: () -> Void = {}
    var todosChanged: () -> Void = {}
    var focusChanged: (Reply) -> Void = { _ in }

    // 网页这次绑定的是谁。三样齐全才算数。
    private var account = "", person = "", grant = ""
    private var asking = false
    /// 让网页把录音界面展开，比如从提醒点进来、或录音意外停了。
    private var showRecorder = false
    /// 网页把录音界面画出来了。
    private var drawn = false
    private var alarmShown = false
    private var quiet = false
    private var noticesAllowed = true
    private var levels: Task<Void, Never>?
    private var levelRun = 0
    private weak var player: AVPlayerViewController?

    init(shell: WebShell, store: TakeStore, recorder: Recorder, reminders: Reminders, uploads: Uploads) {
        self.shell = shell
        self.store = store
        self.recorder = recorder
        self.reminders = reminders
        self.uploads = uploads
        super.init()
        recorder.changed = { [weak self] in self?.report() }
        recorder.listening = { [weak self] in self?.quietPage($0) }
        shell.microphoneTaken = { [weak recorder] in recorder?.isRecording ?? false }
        uploads.changed = { [weak self] in self?.report() }
    }

    private var web: WKWebView { shell.web }
    private var onSite: Bool { web.url.map(Site.owns) ?? false }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, onSite, let text = message.body as? String,
              let fields = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return }
        let command = Reply(fields: fields)
        switch command.text("type") {
        case "lecture": command.text("action") == "bind" ? bind(command) : run(command)
        case "page":
            switch command.text("login") {
            case "lost": signOut()
            case "check": signedIn()
            default: if let session = command.part("focus") { focusChanged(session) } else if command.text("todos") == "changed" { todosChanged() }
            }
        default: break
        }
    }

    // MARK: 现在是谁

    private func bind(_ command: Reply) {
        // 网页说的账号，要和它自己存的登录身份对得上。
        let owner = command.text("pageOwner")
        guard owner.wholeMatch(of: /[0-9a-f]{64}/) != nil else {
            // 刚登录时，网页第一声“绑定”比它存下身份还早，那不是退出。真退出了，网页一定另外会说。
            if !command.flag("offline") { forget() }
            return
        }
        person = owner
        account = command.text("account")
        grant = command.text("scope")
        settle(offline: command.flag("offline"))
    }

    private var claimed: String { Uploader.owner(origin: SiteClient(origin: Site.origin.absoluteString).origin, account: account, recordingScope: person, grant: grant) }

    private func settle(offline: Bool) {
        let old = store.owner, valid = !account.isEmpty && TakeStore.valid(grant)
        // 断网时没法向网站核实，只认和上次一模一样的身份。
        guard valid, !offline || claimed == old else {
            // 还是同一个人，只是网站这会儿没给录音授权：正在录的接着录，不能为这个丢一节课。
            let same = !person.isEmpty && old.hasPrefix(claimed.dropLast(grant.count))
            grant = ""
            resetPage()
            if !same {
                try? store.setOwner("")
                recorder.freeze()
            }
            return
        }
        if claimed != old {
            player?.dismiss(animated: false)
            recorder.freeze()
            do { try store.setOwner(claimed) } catch {
                grant = ""
                return
            }
        }
        tidyUp()
        uploads.signedIn()
        // 小组件那边要是刚才没核对成（网慢、刚登录就赶上换页），借这个机会再来一次。已经认得的，它马上就返回。
        signedIn()
        report()
    }

    /// 上次没收好尾的，接着收：被杀掉的，或者点了“完成”却因为没空间存不下的。
    private func tidyUp() {
        for take in store.mine() where !take.ended && recorder.liveID != take.id { try? store.recover(take.id) }
    }

    /// 网站说登录没了：录音停下，小组件也收起来。
    func signOut() {
        forget()
        signedOut()
    }

    /// 只管录音这边：不再认得是谁，正在录的停下收好，留在原来那个人名下。
    private func forget() {
        account = ""
        person = ""
        grant = ""
        player?.dismiss(animated: false)
        resetPage()
        try? store.setOwner("")
        recorder.freeze()
    }

    private var bound: Bool { !grant.isEmpty && store.owner == claimed }

    private func resetPage() {
        guard onSite else { return }
        web.evaluateJavaScript("window.dispatchEvent(new Event('haoduoyu:lecture-reset'))")
    }

    // MARK: 网页要做什么

    private func run(_ command: Reply) {
        let action = command.text("action"), id = command.text("id")
        if action == "logout" {
            if command.flag("siteLoginLost") { return signOut() }
            // 网站只是不给录音授权时也会这么说，那时登录还在：小组件照旧。还是同一个人，正在录的就接着录。
            guard !person.isEmpty, command.text("pageOwner") == person else { return forget() }
            grant = ""
            return resetPage()
        }
        guard bound, command.text("pageOwner") == person else { return }
        if action == "snapshot" {
            if command.flag("level") { pushLevels() } else { levels?.cancel() }
            return report()
        }
        guard TakeStore.valid(id) else { return }
        do {
            switch action {
            case "start", "resume": return begin(id, fresh: action == "start", title: command.text("title"))
            case "listen": return listen(id)
            case "pause":
                recorder.pause(id)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            case "finish":
                guard let take = store.read(id), store.owns(take), !take.ended else { break }
                try recorder.finish(id)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            case "defer", "classify":
                guard let take = store.read(id), store.owns(take), take.ended, take.isPending, take.saved > 0 else { break }
                try store.update(id) { $0.deferred = action == "defer" }
            case "choose":
                if let mode = Take.Mode(rawValue: command.text("mode")), try store.choose(id, mode) { uploads.go(byHand: true) }
            case "retry": if try store.requestRetry(id) { uploads.go(byHand: true) }
            case "delete":
                try store.requestDelete(id, version: command.number("version"))
                uploads.go()
            default: break
            }
        } catch { complain(error) }
        report()
    }

    private func begin(_ id: String, fresh: Bool, title: String) {
        guard !asking else { return }
        asking = true
        Task {
            let allowed = await AVAudioApplication.requestRecordPermission()
            asking = false
            guard allowed else {
                askForMicrophone()
                return report()
            }
            // 等人点“允许”的工夫，可能已经退出登录了。
            guard bound else { return }
            do {
                if fresh {
                    guard store.current == nil, recorder.liveID == nil else { return report() }
                    guard store.freeSpace >= TakeStore.spaceToStart else { throw TakeStore.Problem(text: "请先腾出 100 MB 空间再录") }
                    let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard name.count <= 40 else { throw TakeStore.Problem(text: "课名请控制在 40 字以内") }
                    try store.create(id, title: name)
                }
                player?.dismiss(animated: false)
                recorder.start(id)
                showRecorder = true
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            } catch { complain(error) }
            report()
            await askForNotices()
        }
    }

    /// 第一次录音时问一次能不能发提醒。先录起来再问，不耽误开头几秒。
    private func askForNotices() async {
        guard recorder.isRecording, !UserDefaults.standard.bool(forKey: "asked-notices") else { return }
        UserDefaults.standard.set(true, forKey: "asked-notices")
        await reminders.ask()
        noticesAllowed = await reminders.allowed()
        report()
    }

    private func complain(_ error: any Error) {
        let text = (error as? TakeStore.Problem)?.text ?? "没能完成，请检查麦克风权限和手机空间。"
        Task { await shell.tell(text) }
    }

    /// 没给麦克风权限时，带人去“设置”里打开。
    func askForMicrophone() {
        guard let host = shell.topController else { return }
        let alert = UIAlertController(title: "还不能录音", message: "请在“设置”里允许好多鱼使用麦克风。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "以后再说", style: .cancel))
        alert.addAction(UIAlertAction(title: "去设置", style: .default) { _ in
            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        })
        host.present(alert, animated: true)
    }

    /// 回听还没归类的原声，用系统的播放界面，一段接一段。
    private func listen(_ id: String) {
        guard let take = store.read(id), store.owns(take), take.isPending, take.ended, !recorder.isRecording, let host = shell.topController else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        let view = AVPlayerViewController()
        view.player = AVQueuePlayer(items: take.parts.indices.map { AVPlayerItem(url: store.audio(id, $0 + 1)) })
        player = view
        host.present(view, animated: true) { view.player?.play() }
    }

    /// 从图标、控制中心或快捷指令点“录音”。等网页核对好是谁再录，最多等 20 秒。
    func startFromOutside() {
        Task {
            for _ in 0..<100 where !bound { try? await Task.sleep(for: .milliseconds(200)) }
            guard bound else { return await shell.tell("录音还没准备好。先登录好多鱼，再点一次录音。") }
            if recorder.liveID == nil, store.current == nil { begin(UUID().uuidString.lowercased(), fresh: true, title: "") } else {
                showRecorder = true
                report()
            }
        }
    }

    // MARK: 告诉网页现在怎样

    /// 录音时网页别抢声音：网页放录音、用麦克风，都会让 iPhone 把我们的录音停掉。
    /// WebKit 数着叫了几次，叫两次“停”就要叫两次“放”，所以只在真的变了时才叫。网页重新打开也还算数，不用再叫。
    private func quietPage(_ now: Bool) {
        if now { web.setMicrophoneCaptureState(.none) }
        guard now != quiet else { return }
        quiet = now
        web.setAllMediaPlaybackSuspended(now)
    }

    /// 回到前台、从提醒点进来。
    func appear() {
        if recorder.liveID != nil { showRecorder = true }
        recorder.appear()
        if bound { tidyUp() }
        watchPage()
        Task {
            noticesAllowed = await reminders.allowed()
            report()
        }
        uploads.go()
    }

    func report() {
        guard bound, onSite else { return }
        // 录音意外停了，收起来的录音界面也要重新展开一次，让人看见原因。
        let alarming = !recorder.alarm.isEmpty
        if alarming, !alarmShown { showRecorder = true }
        alarmShown = alarming
        let facts: [String: Any] = ["owner": person, "scope": grant, "account": account, "rows": store.mine().map(row), "open": showRecorder]
        Task {
            let shown = try? await web.callAsyncJavaScript("""
                if (location.origin !== origin || typeof window.__phoneRecorder !== 'function') return false;
                window.__phoneRecorder(facts);
                return true;
                """, arguments: ["origin": SiteClient(origin: Site.origin.absoluteString).origin, "facts": facts], contentWorld: .page) as? Bool
            if shown == true {
                showRecorder = false
                drawn = true
            }
        }
    }

    /// 正录着，网页却一直没画出来：给人一个原生的出口，不能让录音停不下来。
    private func watchPage() {
        guard recorder.liveID != nil else { return }
        drawn = false
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard let self, !drawn, let id = recorder.liveID, UIApplication.shared.applicationState == .active, let host = shell.topController else { return }
            let alert = UIAlertController(title: recorder.isRecording ? "长录音" : "录音已暂停", message: "页面还没准备好，你可以在这里结束录音。", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "返回", style: .cancel))
            alert.addAction(UIAlertAction(title: "结束录音", style: .default) { [weak self] _ in try? self?.recorder.finish(id) })
            host.present(alert, animated: true)
        }
    }

    private func row(_ take: Take) -> [String: Any] {
        let active = !take.ended, recording = recorder.isRecording(take.id)
        var tip = recorder.warning(take.id)
        if tip.isEmpty { tip = take.tip }
        if tip.isEmpty { tip = take.error }
        if tip.isEmpty, active, !noticesAllowed { tip = "通知没开，录音意外停了没法提醒你。" }
        if tip.isEmpty, !uploads.online { tip = take.isPending ? "原声先存手机，选好类别并联网后才上传。" : "没网也能录，联网后自动上传。" }
        let label = active ? (recording ? "正在录音" : "已暂停") : !take.error.isEmpty ? take.error : take.deleting ? "等待删除"
            : take.site ? take.label : uploads.sending == take.id && take.sent < take.parts.count ? "正在上传 \(take.sent + 1)/\(take.parts.count) 段"
            : take.uploaded < take.saved ? "已存手机，等待上传" : "已上传，等待整理"
        let status = active ? "recording" : !take.error.isEmpty ? "failed" : take.status.isEmpty ? "organizing" : take.status
        return ["id": take.id, "mode": take.mode.rawValue, "has_caption_draft": false, "caption_draft": NSNull(), "captions": NSNull(),
                "deferred": take.deferred, "parts": take.parts.count, "finishing": take.finishing, "active": active, "paused": !recording,
                "title": take.title, "version": take.version, "problem": !take.error.isEmpty, "blocked": take.blocked, "tip": tip,
                "started_at": take.startedAt, "business_day": take.businessDay, "level": recorder.level(take.id), "duration_ms": recorder.elapsed(take),
                "saved": take.saved, "uploaded": take.uploaded, "status_label": label, "created": take.attempted, "deleting": take.deleting,
                "site": take.site, "status": status]
    }

    /// 录音界面开着时，音量条和秒表每秒推十次。网页说不要了就停。
    private func pushLevels() {
        guard levels == nil || levels?.isCancelled == true else { return }
        levelRun += 1
        let run = levelRun
        levels = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, let id = recorder.liveID, recorder.isRecording, bound, let take = store.read(id), !Task.isCancelled else { break }
                let wanted = try? await web.callAsyncJavaScript("return window.__phoneLevel?.(id, level, ms) === true",
                    arguments: ["id": id, "level": recorder.level(id), "ms": recorder.elapsed(take)], contentWorld: .page) as? Bool
                if wanted != true { break }
            }
            if let self, levelRun == run { levels = nil }
        }
    }
}
