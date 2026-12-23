import Foundation

/// 把一串 AAC 包（AAC-LC、16 kHz、单声道）写成标准的 .m4a。
/// 自己拼文件头，是因为系统的写法要等录完才补索引，中途被杀的文件打不开；这里随时能从流水账重新拼出来。
enum M4A {
    /// 解码器靠这两个字节认格式：AAC-LC、16 kHz、单声道。
    static let configuration = Data([0x14, 0x08])

    static func file(packets: [Data]) -> Data {
        let kind = box("ftyp", text("M4A "), long(0), text("M4A mp42isom"))
        // 文件头的长度和里面写的位置无关：先拼一次量长度，再填真正的位置。
        let offset = kind.count + movie(packets, audioAt: 0).count + 8
        var file = kind
        file.append(movie(packets, audioAt: UInt32(offset)))
        file.append(long(UInt32(packets.reduce(8) { $0 + $1.count })))
        file.append(text("mdat"))
        for packet in packets { file.append(packet) }
        return file
    }

    private static func movie(_ packets: [Data], audioAt offset: UInt32) -> Data {
        let count = UInt32(packets.count)
        let rate = UInt32(AACEncoder.sampleRate)
        let samples = count * UInt32(AACEncoder.samplesPerPacket)
        let milliseconds = count * UInt32(AACEncoder.packetMilliseconds)
        let matrix = long(0x0001_0000, 0, 0, 0, 0x0001_0000, 0, 0, 0, 0x4000_0000)

        let movieHeader = box("mvhd", long(0, 0, 0, 1000, milliseconds, 0x0001_0000), short(0x0100, 0), long(0, 0), matrix,
                              Data(count: 24), long(2))
        // 7 = 启用、参与播放。
        let trackHeader = box("tkhd", long(7, 0, 0, 1, 0, milliseconds, 0, 0), short(0, 0, 0x0100, 0), matrix, long(0, 0))
        // 0x55C4 = 语言未指定。
        let mediaHeader = box("mdhd", long(0, 0, 0, rate, samples), short(0x55C4, 0))
        let handler = box("hdlr", long(0, 0), text("soun"), long(0, 0, 0), text("SoundHandler\0"))
        let dataInformation = box("dinf", box("dref", long(0, 1), box("url ", long(1))))

        var sizes = Data(capacity: packets.count * 4)
        for packet in packets { sizes.append(long(UInt32(packet.count))) }
        let table = box("stbl",
                        box("stsd", long(0, 1), sound(packets, rate: rate)),
                        box("stts", long(0, 1, count, UInt32(AACEncoder.samplesPerPacket))),
                        box("stsc", long(0, 1, 1, count, 1)),
                        box("stsz", long(0, 0, count), sizes),
                        box("stco", long(0, 1, offset)))
        let information = box("minf", box("smhd", long(0), short(0, 0)), dataInformation, table)
        return box("moov", movieHeader, box("trak", trackHeader, box("mdia", mediaHeader, handler, information)))
    }

    private static func sound(_ packets: [Data], rate: UInt32) -> Data {
        let largest = UInt32(packets.map(\.count).max() ?? 0)
        var decoder = Data([0x40, 0x15])
        decoder.append(long(largest).suffix(3))
        decoder.append(long(UInt32(AACEncoder.bitRate), UInt32(AACEncoder.bitRate)))
        decoder.append(descriptor(0x05, configuration))
        var stream = Data([0, 1, 0])
        stream.append(descriptor(0x04, decoder))
        stream.append(descriptor(0x06, Data([0x02])))
        return box("mp4a", short(0, 0, 0, 1), long(0, 0), short(1, 16, 0, 0), long(rate << 16),
                   box("esds", long(0), descriptor(0x03, stream)))
    }

    // MARK: 拼装用的小零件，数字都是大端

    private static func descriptor(_ tag: UInt8, _ content: Data) -> Data {
        var data = Data([tag, UInt8(content.count)])
        data.append(content)
        return data
    }

    private static func box(_ name: String, _ parts: Data...) -> Data {
        var data = long(UInt32(parts.reduce(8) { $0 + $1.count }))
        data.append(text(name))
        for part in parts { data.append(part) }
        return data
    }

    private static func text(_ value: String) -> Data { Data(value.utf8) }

    static func long(_ values: UInt32...) -> Data {
        var data = Data(capacity: values.count * 4)
        for value in values { withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) } }
        return data
    }

    private static func short(_ values: UInt16...) -> Data {
        var data = Data(capacity: values.count * 2)
        for value in values { withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) } }
        return data
    }
}
