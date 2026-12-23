#if DEBUG
import AVFAudio

/// 只编进测试版。云端没有麦克风，用一段合成的声音代替；speed 是几倍速，几秒钟就能录出好几段。
@MainActor
final class ToneSource: SoundSource {
    var onLoss: (String, Bool) -> Void = { _, _ in }
    var onReturn: () -> Void = {}
    private(set) var isTaken = false
    private let speed: Int
    private var playing: Task<Void, Never>?
    /// 放到第几个采样了。暂停以后接着数，不从头来。
    private var position = 0

    init(speed: Int) {
        self.speed = max(1, speed)
        // 测试脚本放一个叫 interrupt 的文件当作来电，拿走就是挂断。
        let call = URL.documentsDirectory.appending(path: "probe/interrupt").path
        Task { [weak self] in
            var ringing = false
            while let self {
                let now = FileManager.default.fileExists(atPath: call)
                isTaken = now
                if now, !ringing { onLoss(Microphone.interrupted, true) }
                if !now, ringing { onReturn() }
                ringing = now
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    func start(_ hear: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        let speed = speed
        playing = Task {
            while !Task.isCancelled {
                for _ in 0..<speed {
                    hear(Self.tone(from: position))
                    position += 1600
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    func reconnect() throws {}

    func stop() {
        playing?.cancel()
        playing = nil
    }

    /// 十分之一秒。每一秒的音高都不一样，测试脚本听得出录音从第几秒开始、哪里缺了、哪里重了。
    private static func tone(from start: Int) -> AVAudioPCMBuffer {
        let sound = AVAudioPCMBuffer(pcmFormat: AACEncoder.pcm, frameCapacity: 1600)!
        sound.frameLength = 1600
        for index in 0..<1600 {
            let place = start + index, hertz = 300 + 20 * (place / 16_000 % 100)
            sound.int16ChannelData![0][index] = Int16(9000 * sin(2 * Double.pi * Double(hertz * (place % 16_000)) / 16_000))
        }
        return sound
    }
}
#endif
