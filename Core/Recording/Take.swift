import Foundation

/// 一条录音在手机里的记录。规则和安卓版一致。
struct Take: Equatable, Sendable {
    /// 录完先是 pick（还没选种类），选了日记或长录音才会上传。
    enum Mode: String, Codable, Sendable { case pick, diary, long, note }

    /// 一个封好的文件，最长 5 分钟。时间都是毫秒。
    struct Part: Codable, Equatable, Sendable {
        let start: Int
        let duration: Int
        let sha: String
        let size: Int
    }

    let id: String
    /// 开录时登录的是谁。换了人，这条就看不见、也不会上传。
    let owner: String
    let title: String
    let startedAt: Int
    /// 北京时间的日期，按开录那一刻算。
    let businessDay: String

    var mode = Mode.pick
    var parts: [Part] = []
    var saved = 0
    var ended = false
    /// 已经点了“完成”，还没收好尾。中途被杀，下次打开接着收。
    var finishing = false
    /// 点过“稍后归类”。
    var deferred = false
    var tip = ""
    var error = ""

    // 上传
    /// 发出过建立请求，网站那边可能已经有了。
    var attempted = false
    var created = false
    var version = 1
    var sent = 0
    /// 正在传的那一段，已经放好几小块。
    var block = 0
    var uploaded = 0
    var attempt = 0
    /// 最早什么时候再试，毫秒时间戳。
    var next = 0
    var retry = false
    /// 网站明确不收，不再自动重试，等人处理。
    var blocked = false
    /// 网站已经收齐。
    var site = false
    var label = ""
    var status = ""
    var deleting = false
    var deleteVersion = 0

    var isPending: Bool { mode == .pick }
}

/// 以后加了新字段，旧记录里没有的一律用默认值，不能因此读不出来。
extension Take: Codable {
    private enum Key: String, CodingKey {
        case id, owner, title, startedAt, businessDay, mode, parts, saved, ended, finishing, deferred, tip, error, attempted, created, version,
             sent, block, uploaded, attempt, next, retry, blocked, site, label, status, deleting, deleteVersion
    }

    init(from decoder: any Decoder) throws {
        let row = try decoder.container(keyedBy: Key.self)
        id = try row.decode(String.self, forKey: .id)
        owner = try row.decode(String.self, forKey: .owner)
        title = try row.decode(String.self, forKey: .title)
        startedAt = try row.decode(Int.self, forKey: .startedAt)
        businessDay = try row.decode(String.self, forKey: .businessDay)
        mode = try row.decodeIfPresent(Mode.self, forKey: .mode) ?? .pick
        parts = try row.decodeIfPresent([Part].self, forKey: .parts) ?? []
        saved = try row.decodeIfPresent(Int.self, forKey: .saved) ?? 0
        ended = try row.decodeIfPresent(Bool.self, forKey: .ended) ?? false
        finishing = try row.decodeIfPresent(Bool.self, forKey: .finishing) ?? false
        deferred = try row.decodeIfPresent(Bool.self, forKey: .deferred) ?? false
        tip = try row.decodeIfPresent(String.self, forKey: .tip) ?? ""
        error = try row.decodeIfPresent(String.self, forKey: .error) ?? ""
        attempted = try row.decodeIfPresent(Bool.self, forKey: .attempted) ?? false
        created = try row.decodeIfPresent(Bool.self, forKey: .created) ?? false
        version = try row.decodeIfPresent(Int.self, forKey: .version) ?? 1
        sent = try row.decodeIfPresent(Int.self, forKey: .sent) ?? 0
        block = try row.decodeIfPresent(Int.self, forKey: .block) ?? 0
        uploaded = try row.decodeIfPresent(Int.self, forKey: .uploaded) ?? 0
        attempt = try row.decodeIfPresent(Int.self, forKey: .attempt) ?? 0
        next = try row.decodeIfPresent(Int.self, forKey: .next) ?? 0
        retry = try row.decodeIfPresent(Bool.self, forKey: .retry) ?? false
        blocked = try row.decodeIfPresent(Bool.self, forKey: .blocked) ?? false
        site = try row.decodeIfPresent(Bool.self, forKey: .site) ?? false
        label = try row.decodeIfPresent(String.self, forKey: .label) ?? ""
        status = try row.decodeIfPresent(String.self, forKey: .status) ?? ""
        deleting = try row.decodeIfPresent(Bool.self, forKey: .deleting) ?? false
        deleteVersion = try row.decodeIfPresent(Int.self, forKey: .deleteVersion) ?? 0
    }

    func encode(to encoder: any Encoder) throws {
        var row = encoder.container(keyedBy: Key.self)
        try row.encode(id, forKey: .id)
        try row.encode(owner, forKey: .owner)
        try row.encode(title, forKey: .title)
        try row.encode(startedAt, forKey: .startedAt)
        try row.encode(businessDay, forKey: .businessDay)
        try row.encode(mode, forKey: .mode)
        try row.encode(parts, forKey: .parts)
        try row.encode(saved, forKey: .saved)
        try row.encode(ended, forKey: .ended)
        try row.encode(finishing, forKey: .finishing)
        try row.encode(deferred, forKey: .deferred)
        try row.encode(tip, forKey: .tip)
        try row.encode(error, forKey: .error)
        try row.encode(attempted, forKey: .attempted)
        try row.encode(created, forKey: .created)
        try row.encode(version, forKey: .version)
        try row.encode(sent, forKey: .sent)
        try row.encode(block, forKey: .block)
        try row.encode(uploaded, forKey: .uploaded)
        try row.encode(attempt, forKey: .attempt)
        try row.encode(next, forKey: .next)
        try row.encode(retry, forKey: .retry)
        try row.encode(blocked, forKey: .blocked)
        try row.encode(site, forKey: .site)
        try row.encode(label, forKey: .label)
        try row.encode(status, forKey: .status)
        try row.encode(deleting, forKey: .deleting)
        try row.encode(deleteVersion, forKey: .deleteVersion)
    }
}
