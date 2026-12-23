import AVFAudio
import XCTest

final class AudioTests: XCTestCase {
    private var folder = URL.temporaryDirectory

    override func setUpWithError() throws {
        folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    /// 一段正弦音，像麦克风那样一小块一小块地来。
    private func tone(_ hertz: Double, seconds: Double, startingAt first: Int = 0) -> [AVAudioPCMBuffer] {
        let total = Int(seconds * Double(AACEncoder.sampleRate))
        return stride(from: 0, to: total, by: 700).map { start in
            let length = min(700, total - start)
            let buffer = AVAudioPCMBuffer(pcmFormat: AACEncoder.pcm, frameCapacity: AVAudioFrameCount(length))!
            buffer.frameLength = AVAudioFrameCount(length)
            for index in 0..<length {
                let angle = 2 * Double.pi * hertz * Double(first + start + index) / Double(AACEncoder.sampleRate)
                buffer.int16ChannelData![0][index] = Int16(12_000 * sin(angle))
            }
            return buffer
        }
    }

    private func encode(_ sound: [AVAudioPCMBuffer]) throws -> [Data] {
        let encoder = try AACEncoder()
        var packets = try sound.flatMap { try encoder.encode($0) }
        packets += try encoder.encode(nil)
        return packets
    }

    /// 用系统自己的解码器读回来：时长、响度、音高（数过零点）。
    private func listen(_ data: Data, name: String = "a.m4a", skipping: Double = 0.2) throws -> (seconds: Double, loudness: Double, hertz: Double) {
        let url = folder.appending(path: name)
        try data.write(to: url)
        let file = try AVAudioFile(forReading: url)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        let rate = file.processingFormat.sampleRate
        let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
        let middle = samples.dropFirst(Int(skipping * rate)).dropLast(Int(skipping * rate))
        let loudness = sqrt(middle.reduce(0) { $0 + Double($1 * $1) } / Double(middle.count))
        let crossings = zip(middle, middle.dropFirst()).filter { ($0 < 0) != ($1 < 0) }.count
        return (Double(file.length) / rate, loudness, Double(crossings) / 2 / (Double(middle.count) / rate))
    }

    func testEncodedToneComesBackWithTheRightLengthLoudnessAndPitch() throws {
        let packets = try encode(tone(440, seconds: 10))
        let heard = try listen(M4A.file(packets: packets))
        XCTAssertEqual(heard.seconds, 10, accuracy: 0.3)
        XCTAssertEqual(heard.loudness, 12_000 / 32_768 / 2.0.squareRoot(), accuracy: 0.03)
        XCTAssertEqual(heard.hertz, 440, accuracy: 3)
    }

    func testFiveMinutesStaySmall() throws {
        let packets = try encode(tone(300, seconds: 300))
        XCTAssertEqual(Double(packets.count) * 0.064, 300, accuracy: 0.3)
        XCTAssertLessThan(M4A.file(packets: packets).count, 1_600_000)
    }

    /// 换文件时编码器不停：把同一串包切成两个文件，两边都能单独播放，加起来一个包不少。
    func testCuttingTheStreamIntoTwoFilesLosesNothing() throws {
        let packets = try encode(tone(500, seconds: 8))
        let cut = packets.count / 2
        let first = try listen(M4A.file(packets: Array(packets[..<cut])), name: "1.m4a")
        let second = try listen(M4A.file(packets: Array(packets[cut...])), name: "2.m4a")
        XCTAssertEqual(first.seconds + second.seconds, Double(packets.count) * 0.064, accuracy: 0.3)
        for heard in [first, second] {
            XCTAssertEqual(heard.hertz, 500, accuracy: 3)
            XCTAssertGreaterThan(heard.loudness, 0.2)
        }
    }

    func testJournalSurvivesBeingCutAnywhereInTheLastPacket() throws {
        let packets = try encode(tone(440, seconds: 3))
        let url = folder.appending(path: "1.aac-packets")
        let journal = try PacketJournal(creating: url)
        for packet in packets { try journal.append(packet) }
        try journal.close()
        XCTAssertEqual(try PacketJournal.packets(in: url), packets)

        let whole = try Data(contentsOf: url)
        for missing in [1, 3, packets.last!.count, packets.last!.count + 2] {
            try whole.dropLast(missing).write(to: url)
            XCTAssertEqual(try PacketJournal.packets(in: url), Array(packets.dropLast()), "少了 \(missing) 个字节")
        }
        let rescued = try listen(M4A.file(packets: PacketJournal.packets(in: url)))
        XCTAssertEqual(rescued.hertz, 440, accuracy: 3)
    }

    func testJournalStopsAtDamagedBytesInsteadOfCrashing() throws {
        let url = folder.appending(path: "bad")
        var bytes = M4A.long(3)
        bytes.append(Data([1, 2, 3]))
        bytes.append(Data(repeating: 0xFF, count: 40))
        try bytes.write(to: url)
        XCTAssertEqual(try PacketJournal.packets(in: url), [Data([1, 2, 3])])
        try Data().write(to: url)
        XCTAssertEqual(try PacketJournal.packets(in: url), [])
    }

    func testAnExistingJournalIsNeverOverwritten() throws {
        let url = folder.appending(path: "1.aac-packets")
        try Data([9]).write(to: url)
        XCTAssertThrowsError(try PacketJournal(creating: url))
        XCTAssertEqual(try Data(contentsOf: url), Data([9]))
    }
}
