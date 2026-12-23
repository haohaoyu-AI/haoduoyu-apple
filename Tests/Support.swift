import AVFAudio
import XCTest

/// 每个测试一个用完就删的文件夹，加上造声音、听声音的工具。
class FolderTestCase: XCTestCase {
    private(set) var folder = URL.temporaryDirectory

    override func setUpWithError() throws {
        folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    /// 一段正弦音，像麦克风那样一小块一小块地来。
    func tone(_ hertz: Double, seconds: Double, startingAt first: Int = 0, block: Int = 700) -> [AVAudioPCMBuffer] {
        let total = Int(seconds * Double(AACEncoder.sampleRate))
        return stride(from: 0, to: total, by: block).map { start in
            let length = min(block, total - start)
            let buffer = AVAudioPCMBuffer(pcmFormat: AACEncoder.pcm, frameCapacity: AVAudioFrameCount(length))!
            buffer.frameLength = AVAudioFrameCount(length)
            for index in 0..<length {
                let angle = 2 * Double.pi * hertz * Double(first + start + index) / Double(AACEncoder.sampleRate)
                buffer.int16ChannelData![0][index] = Int16(12_000 * sin(angle))
            }
            return buffer
        }
    }

    struct Heard { let seconds: Double, loudness: Double, hertz: Double }

    /// 用系统自己的解码器读回来：时长、响度、音高（数过零点）。掐头去尾，不算编码器开头那一点空白。
    func listen(to url: URL, trimming: Double = 0.2) throws -> Heard {
        let file = try AVAudioFile(forReading: url)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        let rate = file.processingFormat.sampleRate
        let samples = UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
        let edge = Int(trimming * rate)
        var energy = 0.0, crossings = 0
        for index in edge..<(samples.count - edge) {
            energy += Double(samples[index] * samples[index])
            if (samples[index] < 0) != (samples[index - 1] < 0) { crossings += 1 }
        }
        let count = Double(samples.count - 2 * edge)
        return Heard(seconds: Double(file.length) / rate, loudness: (energy / count).squareRoot(), hertz: Double(crossings) / 2 / (count / rate))
    }

    func listen(to data: Data) throws -> Heard {
        let url = folder.appending(path: UUID().uuidString + ".m4a")
        try data.write(to: url)
        return try listen(to: url)
    }
}
