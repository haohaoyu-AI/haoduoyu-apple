import AVFAudio

/// 声音从哪里来。平时是麦克风，测试版可以换成合成的声音。
@MainActor
protocol SoundSource: AnyObject {
    /// 声音没了，给人看的原因。
    var onLoss: (String) -> Void { get set }
    /// 打断结束，系统说可以接着录。
    var onReturn: () -> Void { get set }
    func start(_ hear: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws
    /// 声音还是没来时，重新接一次。
    func reconnect() throws
    func stop()
}

/// iPhone 的麦克风。锁屏、切走都接着录，插拔耳机自动接上，被来电打断就如实上报。
@MainActor
final class Microphone: SoundSource {
    static let interrupted = "被来电或别的录音打断，结束后点「继续」。"
    static let unplugged = "麦克风已断开，请检查设备后继续。"

    var onLoss: (String) -> Void = { _ in }
    var onReturn: () -> Void = {}

    private var engine = AVAudioEngine()
    private var hear: (@Sendable (AVAudioPCMBuffer) -> Void)?
    private var watching: [any NSObjectProtocol] = []

    func start(_ hear: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        self.hear = hear
        watch()
        do {
            try open(mixing: true)
        } catch {
            // 在后台重新开录时，系统不许能混音的录音启动，换成独占的再试一次。
            do { try open(mixing: false) } catch {
                stop()
                throw error
            }
        }
    }

    func reconnect() throws {
        guard hear != nil else { return }
        engine.stop()
        try AVAudioSession.sharedInstance().setActive(true)
        try connect()
    }

    func stop() {
        hear = nil
        watching.forEach { NotificationCenter.default.removeObserver($0) }
        watching = []
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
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
        let input = engine.inputNode, format = input.outputFormat(forBus: 0)
        guard let hear, let resampler = Resampler(from: format) else { throw TakeStore.Problem(text: Self.unplugged) }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 4096, format: format, block: Self.tap(resampler, hear))
        engine.prepare()
        try engine.start()
    }

    /// 单独写成不属于主线程的函数：系统在自己的声音线程上调它，沾上主线程会当场闪退。
    nonisolated private static func tap(_ resampler: Resampler, _ hear: @escaping @Sendable (AVAudioPCMBuffer) -> Void) -> AVAudioNodeTapBlock {
        { sound, _ in if let ready = resampler.convert(sound) { hear(ready) } }
    }

    private func watch() {
        guard watching.isEmpty else { return }
        listen(AVAudioSession.interruptionNotification) { microphone, info in
            guard let kind = (info[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init) else { return }
            if kind == .began { return microphone.onLoss(Self.interrupted) }
            let options = AVAudioSession.InterruptionOptions(rawValue: info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            if options.contains(.shouldResume) { microphone.onReturn() }
        }
        listen(AVAudioSession.mediaServicesWereResetNotification) { microphone, _ in
            // 旧的引擎已经废了。苹果要求等人来点，不能自己接着录。
            microphone.engine = AVAudioEngine()
            microphone.onLoss("手机的声音服务重启了，请点「继续」。")
        }
        // 插拔耳机、换音箱：引擎会自己停，换成新格式再接上。
        listen(.AVAudioEngineConfigurationChange) { microphone, _ in
            guard microphone.hear != nil else { return }
            do { try microphone.reconnect() } catch { microphone.onLoss(Self.unplugged) }
        }
    }

    private func listen(_ name: Notification.Name, _ react: @escaping @MainActor (Microphone, [String: any Sendable]) -> Void) {
        watching.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
            var info: [String: any Sendable] = [:]
            for case let (key as String, value as UInt) in note.userInfo ?? [:] { info[key] = value }
            let facts = info
            MainActor.assumeIsolated { if let self { react(self, facts) } }
        })
    }
}
