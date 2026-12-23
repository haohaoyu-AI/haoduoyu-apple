import AVFAudio
import os

/// 正在录的那一条。声音可以从任何线程送进来，在自己的队列上编码、记流水账，满 5 分钟封一个文件。
final class TakeWriter: @unchecked Sendable {
    enum Ending: Equatable, Sendable {
        /// 人点了暂停或完成。
        case asked
        /// 录满了。
        case full
        /// 录不下去了，给人看的原因。
        case problem(String)
    }

    struct Progress: Equatable, Sendable {
        /// 这一条一共录了多少毫秒。
        var elapsed: Int
        var level = 0
        /// 麦克风连着多少毫秒交来的全是零。真的麦克风再安静也有底噪，全是零就是没在听。
        var silent = 0
        /// 分段快用完了，再暂停一次就得结束。
        var lastPart: Bool
    }

    let id: String
    private let store: TakeStore
    private let queue = DispatchQueue(label: "xyz.haoduoyu.recording", qos: .userInitiated)
    private let encoder: AACEncoder
    private let onEnd: @Sendable (Ending) -> Void
    private let shared: OSAllocatedUnfairLock<Progress>
    private let before: Int
    private let mostSamples: Int

    // 下面这些只在 queue 上碰。
    private var journal: PacketJournal?
    private var packets: [Data] = []
    private var partIndex = 0
    private var samples = 0
    private var level = 0
    private var silent = 0
    private var ended = false
    /// 写坏过。流水账末尾可能有半条，后面不能再接着写，留给 recover 去收。
    private var broken = false

    /// 接着已经存好的部分往下录。录之前要先 recover 过。
    init(store: TakeStore, id: String, onEnd: @escaping @Sendable (Ending) -> Void) throws {
        guard let take = store.read(id), !take.ended, !TakeStore.isFull(take) else { throw TakeStore.Problem(text: "这条录音已经结束") }
        self.store = store
        self.id = id
        self.onEnd = onEnd
        encoder = try AACEncoder()
        before = take.saved
        let room = min((TakeStore.mostParts - take.parts.count) * TakeStore.partLength, TakeStore.longest - take.saved)
        mostSamples = room * (AACEncoder.sampleRate / 1000)
        shared = OSAllocatedUnfairLock(initialState: Progress(elapsed: take.saved, lastPart: take.parts.count >= TakeStore.mostParts - 1))
    }

    var progress: Progress { shared.withLock { $0 } }

    /// 一段是 4687.5 个包，单双数轮流进位，36 段正好 3 小时。
    static func packetsInPart(_ index: Int) -> Int {
        TakeStore.partLength / AACEncoder.packetMilliseconds + (index.isMultiple(of: 2) ? 1 : 0)
    }

    /// 送进一段声音，必须是 AACEncoder.pcm 格式，送进来以后不要再改它。
    func hear(_ sound: AVAudioPCMBuffer) {
        let handed = Handed(sound: sound)
        queue.async { [self] in write(handed.sound) }
    }

    /// 收尾：把编码器里剩下的也写完、封好，然后回报。
    func stop() { queue.async { [self] in finish(.asked) } }

    private struct Handed: @unchecked Sendable { let sound: AVAudioPCMBuffer }

    // MARK: 队列上的活

    private var elapsed: Int { before + samples / (AACEncoder.sampleRate / 1000) }

    private func write(_ sound: AVAudioPCMBuffer) {
        guard !ended else { return }
        let room = mostSamples - samples
        if Int(sound.frameLength) > room { sound.frameLength = AVAudioFrameCount(room) }
        do {
            let fresh = try encoder.encode(sound)
            samples += Int(sound.frameLength)
            if let ending = try keep(fresh) { return finish(ending) }
        } catch {
            broken = true
            return finish(.problem(store.freeSpace < TakeStore.spaceToContinue ? "空间不足，请腾出空间后继续" : "录音中断，检查麦克风和可用空间后可继续"))
        }
        level = max(Self.level(sound), level * 7 / 8)
        silent = Self.isDead(sound) ? silent + Int(sound.frameLength) / (AACEncoder.sampleRate / 1000) : 0
        let now = (elapsed, level, silent)
        shared.withLock {
            $0.elapsed = now.0
            $0.level = now.1
            $0.silent = now.2
        }
        if samples >= mostSamples { finish(.full) }
    }

    /// 每个包先进流水账。够一段就封，封完看看还能不能接着录。
    private func keep(_ fresh: [Data]) throws -> Ending? {
        for packet in fresh {
            if journal == nil {
                guard let take = store.read(id), !TakeStore.isFull(take) else { return .full }
                journal = try PacketJournal(creating: store.journal(id, take.parts.count + 1))
            }
            try journal?.append(packet)
            packets.append(packet)
            guard packets.count >= Self.packetsInPart(partIndex) else { continue }
            try seal(TakeStore.partLength)
            guard let sealed = store.read(id), !TakeStore.isFull(sealed) else { return .full }
            let last = sealed.parts.count >= TakeStore.mostParts - 1
            shared.withLock { $0.lastPart = last }
            if store.freeSpace < TakeStore.spaceToContinue { return .problem("空间不足，请腾出空间后继续") }
        }
        return nil
    }

    private func seal(_ duration: Int) throws {
        let ready = packets
        packets = []
        partIndex += 1
        try journal?.close()
        journal = nil
        // 这一步没成也不要紧：流水账还在磁盘上，下次 recover 会接着封。
        try store.seal(id, packets: ready, duration: duration)
    }

    private func finish(_ ending: Ending) {
        guard !ended else { return }
        ended = true
        var result = ending
        do { try wrapUp() } catch {
            if case .problem = ending {} else { result = .problem("录音末尾未能保存，请检查手机空间") }
        }
        shared.withLock { $0.level = 0 }
        onEnd(result)
    }

    private func wrapUp() throws {
        guard !broken else {
            try journal?.close()
            return
        }
        _ = try keep(encoder.encode(nil))
        // 恰好在换文件的那一下停，下一段只剩一两个包，系统放不出来：不封，留给 recover 挪开。
        if packets.count > 2 { try seal(max(1, elapsed - (store.read(id)?.saved ?? 0))) } else { try journal?.close() }
    }

    private static func isDead(_ sound: AVAudioPCMBuffer) -> Bool {
        guard let samples = sound.int16ChannelData?[0] else { return false }
        return (0..<Int(sound.frameLength)).allSatisfy { samples[$0] == 0 }
    }

    /// 和安卓版同一个算法：去掉直流以后的均方根。
    static func level(_ sound: AVAudioPCMBuffer) -> Int {
        let count = Int(sound.frameLength)
        guard count > 0, let samples = sound.int16ChannelData?[0] else { return 0 }
        var sum = 0, squares = 0
        for index in 0..<count {
            let sample = Int(samples[index])
            sum += sample
            squares += sample * sample
        }
        let mean = Double(sum) / Double(count)
        return Int(max(0, Double(squares) / Double(count) - mean * mean).squareRoot())
    }
}
