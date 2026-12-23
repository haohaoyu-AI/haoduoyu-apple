import AVFAudio

/// 16 kHz 单声道的声音进，AAC 包出。一次连续录音从头到尾只用一个编码器，换文件时不停，接缝处不丢声音。
final class AACEncoder {
    static let sampleRate = 16_000
    static let samplesPerPacket = 1024
    static let packetMilliseconds = 64
    static let bitRate = 32_000
    /// 送进来的声音要是这个格式。
    static var pcm: AVAudioFormat {
        AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(sampleRate), channels: 1, interleaved: true)!
    }

    enum Failure: Error { case unavailable, encoding }

    private let converter: AVAudioConverter
    private let output: AVAudioFormat

    init() throws {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: Self.sampleRate, AVNumberOfChannelsKey: 1]
        guard let output = AVAudioFormat(settings: settings), let converter = AVAudioConverter(from: Self.pcm, to: output) else {
            throw Failure.unavailable
        }
        converter.bitRate = Self.bitRate
        self.output = output
        self.converter = converter
    }

    /// 送进一段声音，拿回已经编好的包。传 nil 表示录完了，把编码器里剩下的也交出来，之后这个编码器不能再用。
    func encode(_ sound: AVAudioPCMBuffer?) throws -> [Data] {
        let feed = Feed(sound)
        var packets: [Data] = []
        while true {
            let room = AVAudioCompressedBuffer(format: output, packetCapacity: 16, maximumPacketSize: converter.maximumOutputPacketSize)
            var problem: NSError?
            let status = converter.convert(to: room, error: &problem) { _, state in feed.next(state) }
            if status == .error { throw problem ?? Failure.encoding }
            if let descriptions = room.packetDescriptions {
                for index in 0..<Int(room.packetCount) where descriptions[index].mDataByteSize > 0 {
                    let packet = descriptions[index]
                    packets.append(Data(bytes: room.data + Int(packet.mStartOffset), count: Int(packet.mDataByteSize)))
                }
            }
            // 只有“这批装满了”才需要再来一轮。
            if status != .haveData || room.packetCount == 0 { return packets }
        }
    }

    /// 转换器来要声音时，把这一段交出去一次；再要就告诉它“先没有了”或“全完了”。
    private final class Feed: @unchecked Sendable {
        private var sound: AVAudioPCMBuffer?
        private let finished: Bool

        init(_ sound: AVAudioPCMBuffer?) {
            self.sound = sound
            finished = sound == nil
        }

        func next(_ state: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
            if let ready = sound {
                sound = nil
                state.pointee = .haveData
                return ready
            }
            state.pointee = finished ? .endOfStream : .noDataNow
            return nil
        }
    }
}
