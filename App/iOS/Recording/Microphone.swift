import AVFAudio

/// 声音从哪里来。平时是麦克风，测试版可以换成合成的声音。
@MainActor
protocol SoundSource: AnyObject {
    /// 声音没了：给人看的原因，以及过后会不会还回来。
    var onLoss: (String, Bool) -> Void { get set }
    /// 打断结束，可以接着录了。停着的时候也会叫。
    var onReturn: () -> Void { get set }
    /// 麦克风正被来电之类占着，还没还回来。
    var isTaken: Bool { get }
    func start(_ hear: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws
    /// 声音还是没来时，重新接一次。
    func reconnect() throws
    func stop()
}

/// iPhone 的麦克风。锁屏、切走都接着录，插拔耳机自动接上，被来电打断就如实上报。
@MainActor
final class Microphone: SoundSource {
    static let interrupted = "被通话或其他应用打断了，结束后会自动接着录。"
    static let unplugged = "麦克风已断开，请检查设备后继续。"
    static let dropped = "麦克风断开了，正在重新接上。"

    var onLoss: (String, Bool) -> Void = { _, _ in }
    var onReturn: () -> Void = {}

    private var engine = AVAudioEngine()
    private var hear: (@Sendable (AVAudioPCMBuffer) -> Void)?
    private var repairs: Task<Void, Never>?
    /// 系统把声音收走了，还没还回来。
    private var taken = false
    var isTaken: Bool { taken }

    init() { watch() }

    func start(_ hear: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        self.hear = hear
        do {
            try open(mixing: true)
        } catch {
            // 在后台重新开录时，系统不许能混音的录音启动，换成独占的再试一次。
            do { try open(mixing: false) } catch {
                stop()
                throw error
            }
        }
        taken = false
    }

    func reconnect() throws {
        guard hear != nil else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            try connect()
        } catch {
            // 锁着屏插拔耳机就会走到这里：在后台，系统不许能混音的录音重新启动，换成独占的再试一次。
            try open(mixing: false)
        }
    }

    func stop() {
        hear = nil
        repairs?.cancel()
        engine.stop()
        // 被打断时不能说“我用完了”，说了系统就不会再告诉我们打断结束。
        if !taken { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }

    private func open(mixing: Bool) throws {
        let session = AVAudioSession.sharedInstance()
        // 能混音：边录课边听、边看别的，录音不停。不用蓝牙通话的麦克风，音质太差。
        var options: AVAudioSession.CategoryOptions = [.defaultToSpeaker, .allowBluetoothA2DP]
        if mixing { options.insert(.mixWithOthers) }
        try session.setCategory(.playAndRecord, mode: .default, options: options)
        // 只是响铃不打断，接起来才打断。
        try? session.setPrefersNoInterruptionsFromSystemAlerts(true)
        try session.setActive(true)
        try connect()
    }

    private func connect() throws {
        // 每次都用新的引擎：有的手机打完电话，旧引擎看着在跑，却再也收不到声音。旧的过一会儿再放手，正在收尾时放手会卡死。
        let old = engine
        old.stop()
        Task {
            try? await Task.sleep(for: .seconds(2))
            _ = old
        }
        engine = AVAudioEngine()
        // 麦克风没接好时格式是 0。拿不对的格式去装，系统会直接让 App 闪退，所以先核对。
        let input = engine.inputNode, hardware = input.inputFormat(forBus: 0), format = input.outputFormat(forBus: 0)
        guard let hear, hardware.sampleRate > 0, hardware.channelCount > 0, format.sampleRate == hardware.sampleRate,
              let resampler = Resampler(from: format) else { throw TakeStore.Problem(text: Self.unplugged) }
        input.installTap(onBus: 0, bufferSize: 4096, format: format, block: Self.tap(resampler, hear))
        engine.prepare()
        try engine.start()
    }

    /// 单独写成不属于主线程的函数：系统在自己的声音线程上调它，沾上主线程会当场闪退。
    nonisolated private static func tap(_ resampler: Resampler, _ hear: @escaping @Sendable (AVAudioPCMBuffer) -> Void) -> AVAudioNodeTapBlock {
        { sound, _ in if let ready = resampler.convert(sound) { hear(ready) } }
    }

    /// 插拔耳机、换音箱：新设备要一会儿才好，隔一下再试，共五次。放在 Task 里做，在通知里就地换掉引擎会卡死。
    private func repair() {
        guard hear != nil, !taken else { return }
        repairs?.cancel()
        repairs = Task { [weak self] in
            for wait in [0, 300, 700, 1500, 3000] {
                try? await Task.sleep(for: .milliseconds(wait))
                guard let self, !Task.isCancelled, hear != nil, !taken else { return }
                if (try? reconnect()) != nil { return }
            }
            self?.onLoss(Self.dropped, true)
        }
    }

    // MARK: 系统来的消息

    private func watch() {
        listen(AVAudioSession.interruptionNotification) { microphone, info in
            guard let kind = (info[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init) else { return }
            if kind == .began {
                guard microphone.hear != nil else { return }
                microphone.taken = true
                microphone.onLoss(Self.interrupted, true)
            } else {
                // 系统不建议接着录的（比如人自己去放了音乐）也试：能混音，不会打断别人。
                microphone.taken = false
                microphone.onReturn()
            }
        }
        listen(AVAudioSession.mediaServicesWereResetNotification) { microphone, _ in
            // 旧的引擎已经废了。苹果要求等人来点，不能自己接着录。
            microphone.engine = AVAudioEngine()
            microphone.onLoss("手机的声音服务重启了，请点「继续」。", false)
        }
        // 引擎会自己停，按新格式再接上。没停的不用管。
        listen(.AVAudioEngineConfigurationChange) { microphone, _ in if !microphone.engine.isRunning { microphone.repair() } }
    }

    /// 整个 App 只有一个麦克风，一直听着，不用收走。
    private func listen(_ name: Notification.Name, _ react: @escaping @MainActor (Microphone, [String: any Sendable]) -> Void) {
        _ = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
            var info: [String: any Sendable] = [:]
            for case let (key as String, value as UInt) in note.userInfo ?? [:] { info[key] = value }
            let facts = info
            MainActor.assumeIsolated { if let self { react(self, facts) } }
        }
    }
}
