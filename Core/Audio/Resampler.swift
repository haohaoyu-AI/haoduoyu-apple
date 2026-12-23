import AVFAudio

/// 把麦克风给的声音（多半是 48 kHz，耳机、蓝牙各不相同）换成录音要的 16 kHz 单声道。
/// 一个 Resampler 只管一种来源格式，从头到尾只能在同一个线程上用。
final class Resampler: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let ratio: Double

    init?(from format: AVAudioFormat) {
        guard format.sampleRate > 0, format.channelCount > 0, let converter = AVAudioConverter(from: format, to: AACEncoder.pcm) else { return nil }
        converter.downmix = format.channelCount > 1
        converter.sampleRateConverterQuality = AVAudioQuality.high.rawValue
        self.converter = converter
        ratio = Double(AACEncoder.sampleRate) / format.sampleRate
    }

    /// 转换器里会压着一点点，下一段再出来，所以偶尔会是空的。
    func convert(_ sound: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let room = AVAudioFrameCount((Double(sound.frameLength) * ratio).rounded(.up)) + 256
        guard sound.frameLength > 0, let result = AVAudioPCMBuffer(pcmFormat: AACEncoder.pcm, frameCapacity: room) else { return nil }
        let feed = Once(sound)
        let status = converter.convert(to: result, error: nil) { _, state in feed.next(state) }
        return status != .error && result.frameLength > 0 ? result : nil
    }

    private final class Once: @unchecked Sendable {
        private var sound: AVAudioPCMBuffer?
        init(_ sound: AVAudioPCMBuffer) { self.sound = sound }
        func next(_ state: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
            defer { sound = nil }
            state.pointee = sound == nil ? .noDataNow : .haveData
            return sound
        }
    }
}
