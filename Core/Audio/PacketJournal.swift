import Foundation

/// 录音的流水账：每个 AAC 包先记在这里，约每秒强制写进磁盘一次。App 突然被杀，最多丢最后一秒。
final class PacketJournal {
    /// 单声道 AAC 一个包最多 768 字节，留足余量；比这还大说明那几个字节已经坏了。
    private static let largestPacket = 8192
    private static let packetsPerSync = 16

    private let file: FileHandle
    private var waiting = 0

    init(creating url: URL) throws {
        try Data().write(to: url, options: .withoutOverwriting)
        file = try FileHandle(forWritingTo: url)
    }

    func append(_ packet: Data) throws {
        var record = M4A.long(UInt32(packet.count))
        record.append(packet)
        try file.write(contentsOf: record)
        waiting += 1
        if waiting >= Self.packetsPerSync {
            try file.synchronize()
            waiting = 0
        }
    }

    func close() throws {
        try file.synchronize()
        try file.close()
    }

    /// 读回完整的包。断在半个包上时，只丢那半个。
    static func packets(in url: URL) throws -> [Data] {
        let bytes = try Data(contentsOf: url)
        var packets: [Data] = []
        var place = bytes.startIndex
        while bytes.endIndex - place >= 4 {
            let size = bytes[place..<place + 4].reduce(0) { $0 << 8 | Int($1) }
            place += 4
            guard size > 0, size <= largestPacket, bytes.endIndex - place >= size else { break }
            packets.append(Data(bytes[place..<place + size]))
            place += size
        }
        return packets
    }
}
