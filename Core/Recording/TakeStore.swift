import AVFAudio
import CryptoKit
import Foundation

/// 录音在手机里的家。每条一个文件夹：state.json 是记录，1.m4a、2.m4a… 是封好的声音，N.aac-packets 是正在录那段的流水账。
/// 声音录不回来，所以每一步都是先落盘、再验过能放、再记账，最后才删流水账，断在哪一步都接得上。
final class TakeStore: @unchecked Sendable {
    static let longest = 3 * 60 * 60 * 1000
    static let partLength = 5 * 60 * 1000
    static let mostParts = 64
    /// 日记最多收这么多段，再多只能存成长录音。
    static let mostDiaryParts = 24
    static let spaceToStart = 100 * 1024 * 1024
    static let spaceToContinue = 12 * 1024 * 1024

    /// 给人看的原因。
    struct Problem: Error, Equatable { let text: String }

    let root: URL
    private let lock = NSRecursiveLock()
    private var ownerNow: String

    init(root: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var home = root
        // 几十兆的原声不进 iCloud 备份；锁屏后也要写得进去。
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try home.setResourceValues(values)
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: root.path)
        #endif
        self.root = home
        ownerNow = (try? String(contentsOf: home.appending(path: "owner"), encoding: .utf8)) ?? ""
    }

    private func locked<Value>(_ work: () throws -> Value) rethrows -> Value {
        lock.lock()
        defer { lock.unlock() }
        return try work()
    }

    // MARK: 主人

    /// 现在是谁的录音。空的表示没人登录，或还没核对过。
    var owner: String { locked { ownerNow } }

    func setOwner(_ owner: String) throws {
        try locked {
            guard owner != ownerNow else { return }
            try write(Data(owner.utf8), to: root.appending(path: "owner"))
            ownerNow = owner
        }
    }

    func owns(_ take: Take?) -> Bool { locked { take != nil && !ownerNow.isEmpty && take?.owner == ownerNow } }

    // MARK: 读写记录

    static func valid(_ id: String) -> Bool { id.wholeMatch(of: /[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}/) != nil }

    private func folder(_ id: String) -> URL {
        precondition(Self.valid(id))
        return root.appending(path: id, directoryHint: .isDirectory)
    }

    func audio(_ id: String, _ number: Int) -> URL { folder(id).appending(path: "\(number).m4a") }
    func journal(_ id: String, _ number: Int) -> URL { folder(id).appending(path: "\(number).aac-packets") }
    private func record(_ id: String) -> URL { folder(id).appending(path: "state.json") }

    func read(_ id: String) -> Take? {
        guard Self.valid(id) else { return nil }
        return locked { (try? Data(contentsOf: record(id))).flatMap { try? JSONDecoder().decode(Take.self, from: $0) } }
    }

    private func save(_ take: Take) throws { try write(JSONEncoder().encode(take), to: record(take.id)) }

    @discardableResult
    func update(_ id: String, _ change: (inout Take) -> Void) throws -> Take {
        try locked {
            guard var take = read(id) else { throw Problem(text: "录音记录无法读取") }
            change(&take)
            try save(take)
            return take
        }
    }

    /// 当前这个人的录音，新的在前。
    func mine() -> [Take] {
        locked {
            let ids = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
            return ids.compactMap(read).filter(owns).sorted { $0.startedAt > $1.startedAt }
        }
    }

    /// 还没结束的那一条，最多一条。
    var current: Take? { mine().first { !$0.ended } }

    func create(_ id: String, title: String, at now: Date = .now) throws {
        try locked {
            guard current == nil, !ownerNow.isEmpty, Self.valid(id), !FileManager.default.fileExists(atPath: folder(id).path) else {
                throw Problem(text: "请先结束正在录的录音")
            }
            try FileManager.default.createDirectory(at: folder(id), withIntermediateDirectories: false)
            try save(Take(id: id, owner: ownerNow, title: title, startedAt: Int(now.timeIntervalSince1970 * 1000), businessDay: Beijing.day(now)))
        }
    }


    /// 录完才能选种类。先记下选择，再去碰网络。
    func choose(_ id: String, _ mode: Take.Mode) throws -> Bool {
        try locked {
            guard let take = read(id), owns(take), take.ended, take.isPending, take.saved > 0,
                  mode == .long || mode == .diary && take.parts.count <= Self.mostDiaryParts else { return false }
            try update(id) { $0.mode = mode }
            return true
        }
    }

    // MARK: 封文件和救回

    static func isFull(_ take: Take) -> Bool { take.saved >= longest || take.parts.count >= mostParts }

    /// 把一批包封成下一个文件。
    func seal(_ id: String, packets: [Data], duration: Int) throws {
        try locked {
            guard let take = read(id) else { throw Problem(text: "录音记录无法读取") }
            guard take.parts.count < Self.mostParts, !packets.isEmpty else { throw Problem(text: "最后几秒没有录好，请继续录音") }
            let target = audio(id, take.parts.count + 1)
            try write(M4A.file(packets: packets), to: target)
            try enter(take, target, duration: duration)
        }
    }

    /// 文件已经在了：验过能放，记上账，流水账就用不着了。
    private func enter(_ take: Take, _ file: URL, duration: Int) throws {
        guard Self.playable(file) > 0 else { throw Problem(text: "最后几秒没有录好，请继续录音") }
        let length = min(duration, Self.partLength, Self.longest - take.saved)
        guard length > 0 else { throw Problem(text: "已到录音上限") }
        let bytes = try Data(contentsOf: file)
        try update(take.id) {
            $0.parts.append(Take.Part(start: take.saved, duration: length, sha: Self.sha(bytes), size: bytes.count))
            $0.saved += length
        }
        try? FileManager.default.removeItem(at: journal(take.id, take.parts.count + 1))
    }

    /// 上次没好好收尾（被杀、没电）时，把没封完的那段救回来。
    func recover(_ id: String) throws {
        try locked {
            guard let take = read(id), !take.ended else { return }
            let number = take.parts.count + 1, file = audio(id, number), log = journal(id, number)
            if Self.playable(file) > 0 {
                // 时长按流水账里的包数算：解码器报的会短一点点，因为它去掉了编码开头的空白。
                let packets = (try? PacketJournal.packets(in: log).count) ?? 0
                try enter(take, file, duration: packets > 0 ? packets * AACEncoder.packetMilliseconds : Self.playable(file))
            } else if FileManager.default.fileExists(atPath: log.path) {
                let packets = try PacketJournal.packets(in: log)
                // 一两个包（0.13 秒）的尾巴系统放不出来，封了也过不了“能放”这一关。挪开它，不能让整条录音结束不了。
                if packets.count > 2 {
                    try seal(id, packets: packets, duration: packets.count * AACEncoder.packetMilliseconds)
                } else if try Data(contentsOf: log).isEmpty {
                    try FileManager.default.removeItem(at: log)
                } else {
                    // 有内容却读不出来：原样留着，不影响接着录。
                    try FileManager.default.moveItem(at: log, to: folder(id).appending(path: "interrupted-\(UUID().uuidString)"))
                    try update(id) { $0.tip = "录音曾中断，末尾可能缺几秒。可继续或结束。" }
                }
            }
            guard let now = read(id) else { return }
            if now.finishing || Self.isFull(now) {
                try end(id)
            } else if now.tip.isEmpty {
                try update(id) { $0.tip = "上次中断，已保留录音。请点继续或结束。" }
            }
        }
    }

    func end(_ id: String) throws {
        try update(id) {
            $0.ended = true
            $0.finishing = false
            $0.tip = ""
            if $0.saved == 0 { $0.error = "未能录到声音，可删除后重新录" }
        }
    }

    // MARK: 重试和删除

    func requestRetry(_ id: String) throws -> Bool {
        try locked {
            guard let take = read(id), owns(take), take.ended, !take.isPending, !take.retry, take.site || !take.error.isEmpty else { return false }
            try update(id) {
                $0.retry = true
                $0.blocked = false
                $0.error = ""
                $0.next = 0
            }
            return true
        }
    }

    /// 没上过网站的直接删；网站可能已经有的，先记下来，等网站也删了再清掉手机里的。
    func requestDelete(_ id: String, version: Int) throws {
        try locked {
            guard let take = read(id), owns(take), take.ended else { return }
            guard take.attempted else { return try clear(id) }
            try update(id) {
                $0.deleting = true
                $0.blocked = false
                $0.deleteVersion = version
                $0.error = ""
                $0.next = 0
                $0.retry = false
            }
        }
    }

    func clear(_ id: String) throws { try locked { try FileManager.default.removeItem(at: folder(id)) } }

    // MARK: 小零件

    var freeSpace: Int {
        // URL 会记住上次问到的数。不先忘掉，人腾出了空间，这里还说没有。
        var fresh = root
        fresh.removeAllCachedResourceValues()
        let values = try? fresh.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        let important = Int(values?.volumeAvailableCapacityForImportantUsage ?? 0)
        return important > 0 ? important : values?.volumeAvailableCapacity ?? 0
    }

    static func sha(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    /// 系统能不能打开它，能的话有多长（毫秒）。
    static func playable(_ file: URL) -> Int {
        guard FileManager.default.fileExists(atPath: file.path), let sound = try? AVAudioFile(forReading: file) else { return 0 }
        return Int(Double(sound.length) / sound.processingFormat.sampleRate * 1000)
    }

    /// 写到旁边、强制落盘、再一次性换名：任何时候断掉，看到的不是旧的就是新的，不会是半个。
    private func write(_ data: Data, to target: URL) throws {
        let draft = target.appendingPathExtension("tmp")
        try data.write(to: draft)
        let file = try FileHandle(forWritingTo: draft)
        try file.synchronize()
        try file.close()
        guard rename(draft.path, target.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}
