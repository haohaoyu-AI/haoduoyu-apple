import AppKit
import WebKit

/// Mac 上录音用的是网页自己的录音机：声音它自己存、自己传，和在浏览器里一样。
/// 这里只做三件事：知道它是不是在录、录了多久；替人点“开始”和“完成”；录着的时候不让电脑打瞌睡。
/// 找的是网页上真的按钮。网站哪天改了样子，这里就点不到，那时只把窗口拿出来，人自己点。
@MainActor
final class PageRecorder {
    /// 网页上的录音按钮现在什么样。
    struct Face: Equatable {
        var recording = false
        /// 按钮上的时间，比如 12:34。
        var time = ""
        /// 网页写的状态：录音中、已暂停、无声音、保存中。宽窗口里没有这行字，是空的。
        var status = ""
    }

    private static let read = """
        const button = document.querySelector('.sidebar-record, .nav-record');
        const on = Boolean(button?.classList.contains('is-recording'));
        return {on, time: on ? (button.querySelector('.nav-label')?.textContent ?? '').trim() : '',
          status: on ? (document.querySelector('.nav-record-status')?.textContent ?? '').trim() : ''};
        """

    private static let pressStart = """
        const button = document.querySelector('[data-rl-action="nav-record"]');
        if (!button || button.disabled || button.classList.contains('is-recording')) return false;
        button.click();
        return true;
        """

    /// 录音页收起来时，“完成”不在页面上：先点一下录音按钮把它展开。
    private static let pressFinish = """
        const find = () => document.querySelector('#rl-rec-layer .rl-full [data-rl-action="stop"]');
        if (!find()) document.querySelector('[data-rl-action="nav-record"]')?.click();
        for (let tries = 0; tries < 15 && (!find() || find().disabled); tries++) await new Promise(done => setTimeout(done, 200));
        const button = find();
        if (!button || button.disabled) return false;
        button.click();
        return true;
        """

    private let shell: WebShell
    private(set) var face = Face()
    /// 开始了、结束了，或者时间走了一秒。
    var changed: () -> Void = {}
    private var watching: NSKeyValueObservation?
    private var ticking: Task<Void, Never>?
    /// 向系统说过“有事在忙”的那张条子，录完要还。
    private var awake: (any NSObjectProtocol)?

    init(shell: WebShell) {
        self.shell = shell
        // 网页开麦克风、关麦克风，系统会来说。
        watching = shell.web.observe(\.microphoneCaptureState) { [weak self] _, _ in
            Task { @MainActor in _ = await self?.look() }
        }
    }

    /// 网页正开着麦克风：长录音，或者按住说话。
    var isCapturing: Bool { shell.web.microphoneCaptureState != .none }

    /// 去网页上看一眼。
    @discardableResult
    func look() async -> Face {
        let seen = try? await shell.web.callAsyncJavaScript(Self.read, contentWorld: .page) as? [String: Any]
        let now = Face(recording: seen?["on"] as? Bool ?? false, time: seen?["time"] as? String ?? "", status: seen?["status"] as? String ?? "")
        if now != face {
            face = now
            changed()
        }
        keepUp(now.recording || isCapturing)
        return now
    }

    /// 点网页上的“开始录音”。网页开麦克风时窗口要在眼前，叫它之前先把窗口拿出来。
    func start() async -> Bool {
        guard await press(Self.pressStart) else { return false }
        // 开麦克风要一两秒。系统没来说的话，自己多看几眼，看到录起来了为止。
        Task {
            for _ in 0..<10 {
                try? await Task.sleep(for: .seconds(1))
                if await look().recording { break }
            }
        }
        return true
    }

    /// 点网页上的“完成”。之后网页会问存成日记还是长录音。
    func finish() async -> Bool { await press(Self.pressFinish) }

    private func press(_ script: String) async -> Bool {
        guard shell.phase == .ready else { return false }
        let pressed = try? await shell.web.callAsyncJavaScript(script, contentWorld: .page) as? Bool
        return pressed == true
    }

    /// busy：网页在录，或者麦克风还开着。
    private func keepUp(_ busy: Bool) {
        if busy {
            // 窗口关着、人不在跟前时，系统会让没事做的 App 打盹，过一阵整台电脑也会睡，录音就断了。
            // 说一声“正在替人办事”：App 不打盹，电脑不因为没人碰而睡。屏幕照样可以黑，合上盖子照样会睡。
            if awake == nil { awake = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "好多鱼正在录音") }
            watch()
        } else if let slip = awake {
            ProcessInfo.processInfo.endActivity(slip)
            awake = nil
        }
    }

    /// 录着的时候每秒看一眼网页上的时间。麦克风关了、网页也不录了，就停。
    private func watch() {
        guard ticking == nil else { return }
        ticking = Task { [weak self] in
            while let self, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                let now = await look()
                if !now.recording, !isCapturing { break }
            }
            self?.ticking = nil
        }
    }
}
