import AVFAudio
import XCTest

final class AudioTests: FolderTestCase {
    private func encode(_ sound: [AVAudioPCMBuffer]) throws -> [Data] {
        let encoder = try AACEncoder()
        var packets = try sound.flatMap { try encoder.encode($0) }
        packets += try encoder.encode(nil)
        return packets
    }

    func testEncodedToneComesBackWithTheRightLengthLoudnessAndPitch() throws {
        let heard = try listen(to: M4A.file(packets: encode(tone(440, seconds: 10))))
        XCTAssertEqual(heard.seconds, 10, accuracy: 0.3)
        XCTAssertEqual(heard.loudness, 12_000 / 32_768 / 2.0.squareRoot(), accuracy: 0.03)
        XCTAssertEqual(heard.hertz, 440, accuracy: 3)
    }

    func testFiveMinutesStaySmall() throws {
        let packets = try encode(tone(300, seconds: 300, block: 8000))
        XCTAssertEqual(Double(packets.count) * 0.064, 300, accuracy: 0.3)
        XCTAssertLessThan(M4A.file(packets: packets).count, 1_600_000)
    }

    /// 换文件时编码器不停：把同一串包切成两个文件，两边都能单独播放，加起来一个包不少。
    func testCuttingTheStreamIntoTwoFilesLosesNothing() throws {
        let packets = try encode(tone(500, seconds: 8))
        let cut = packets.count / 2
        let first = try listen(to: M4A.file(packets: Array(packets[..<cut])))
        let second = try listen(to: M4A.file(packets: Array(packets[cut...])))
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
            try Data(whole.dropLast(missing)).write(to: url)
            XCTAssertEqual(try PacketJournal.packets(in: url), Array(packets.dropLast()), "少了 \(missing) 个字节")
        }
        XCTAssertEqual(try listen(to: M4A.file(packets: PacketJournal.packets(in: url))).hertz, 440, accuracy: 3)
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

final class ResamplerTests: FolderTestCase {
    /// 各种麦克风给的格式：音高、响度、时长换过来都要对。
    func testEveryMicrophoneFormatBecomesTheSameTone() throws {
        for (rate, channels) in [(48_000.0, 1), (48_000, 2), (44_100, 1), (24_000, 1), (16_000, 1), (8000, 1)] as [(Double, AVAudioChannelCount)] {
            let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels)!
            let resampler = try XCTUnwrap(Resampler(from: format))
            var samples: [Int16] = []
            let block = 1024, blocks = Int(rate * 4) / block
            for index in 0..<blocks {
                let sound = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(block))!
                sound.frameLength = AVAudioFrameCount(block)
                for frame in 0..<block {
                    let value = Float(0.4 * sin(2 * Double.pi * 500 * Double(index * block + frame) / rate))
                    for channel in 0..<Int(channels) { sound.floatChannelData![channel][frame] = value }
                }
                if let result = resampler.convert(sound) {
                    samples += UnsafeBufferPointer(start: result.int16ChannelData![0], count: Int(result.frameLength))
                }
            }
            let seconds = Double(blocks * block) / rate
            XCTAssertEqual(Double(samples.count) / 16_000, seconds, accuracy: 0.05, "\(rate) \(channels)")
            let middle = samples.dropFirst(3200).dropLast(3200)
            let crossings = zip(middle, middle.dropFirst()).reduce(0) { $0 + (($1.0 < 0) != ($1.1 < 0) ? 1 : 0) }
            XCTAssertEqual(Double(crossings) / 2 / (Double(middle.count) / 16_000), 500, accuracy: 3, "\(rate) \(channels)")
            let loudness = (middle.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(middle.count)).squareRoot() / 32_768
            XCTAssertEqual(loudness, 0.4 / 2.0.squareRoot(), accuracy: 0.03, "\(rate) \(channels)")
        }
    }
}
