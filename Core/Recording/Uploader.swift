import Foundation

/// 把录好、选过种类的录音交给网站，一次只传一条，一段一段来。每一步都记在本机，断在哪里下次从哪里接。
/// 手机里的原声，要等网站确认归档、数目和时长都对得上，才删。
actor Uploader {
    private let store: TakeStore
    private let site: SiteClient
    private let cookie: @Sendable () async -> String?
    private let now: @Sendable () -> Int
    /// 有一条往前走了一步。编号是正在传的那条，空的表示这会儿没在传。
    private let changed: @Sendable (String?) -> Void

    private var run: Task<Void, Never>?
    private var again = false
    /// 登录过期了的，等网页重新登录、核对过身份再传。
    private var waitingForLogin: Set<String> = []
    /// 手机一点空间都没有时，“过一会儿再试”记不进磁盘，先记在内存里，不然同一条会不停地重来。
    private var resting: [String: Int] = [:]

    init(store: TakeStore, site: SiteClient, cookie: @escaping @Sendable () async -> String?,
         now: @escaping @Sendable () -> Int = { Int(Date.now.timeIntervalSince1970 * 1000) }, changed: @escaping @Sendable (String?) -> Void = { _ in }) {
        self.store = store
        self.site = site
        self.cookie = cookie
        self.now = now
        self.changed = changed
    }

    /// 网页刚核对过身份。
    func signedIn() async {
        waitingForLogin = []
        await wake()
    }

    /// 有新录音、联网了、回到前台，都来叫一声。已经在传就让它传完再看一遍。
    /// 不管谁来叫，都等能传的真的传完才返回：叫的人手里拿着系统给的后台时间，早返回就等于早还回去。
    func wake() async {
        again = true
        if run == nil {
            run = Task {
                while again {
                    again = false
                    while let id = due() {
                        changed(id)
                        await handle(id)
                        changed(nil)
                    }
                }
                run = nil
            }
        }
        await run?.value
    }

    /// 最早什么时候还有事做。空的表示没有。
    func nextTime() -> Int? {
        store.mine().filter { active($0) && !waitingForLogin.contains($0.id) }.map { max($0.retry ? 0 : $0.next, resting[$0.id] ?? 0) }.min()
    }

    private func active(_ take: Take) -> Bool { take.ended && !take.isPending && !take.blocked && (take.deleting || take.saved > 0) }

    /// 先录的先传。
    private func due() -> String? {
        store.mine().reversed().first {
            active($0) && !waitingForLogin.contains($0.id) && (resting[$0.id] ?? 0) <= now() && ($0.retry || $0.next <= now())
        }?.id
    }

    // MARK: 一条录音的一趟

    private func handle(_ id: String) async {
        guard let start = store.read(id) else { return }
        do {
            try await sync(id, deleting: start.deleting)
        } catch let refusal as Refusal {
            // 换了人，或刚点了删除：这趟作废，按新的情况重新来。
            if refusal.code == "CANCELED" { return }
            settle(id, refusal)
        } catch {
            postpone(id, "上传未完成，稍后自动重试")
        }
        // 不管走到哪一步，都不能让同一条立刻再来一遍。
        if due() == id { postpone(id, store.read(id)?.error ?? "") }
        if due() == id { resting[id] = now() + 60_000 }
    }

    private func settle(_ id: String, _ refusal: Refusal) {
        switch refusal.code {
        case "VERSION_CONFLICT":
            _ = try? store.update(id) { $0.deleting = false }
            return block(id, "网站录音已更新，请核对后重新删除")
        case "AUDIO_CACHE_FULL": return postpone(id, "网站空间不足，稍后自动补传", refusal.retryAfter)
        case "SEGMENT_BUSY", "AUDIO_INCOMPLETE": return postpone(id, "网站暂时忙，稍后自动补传", refusal.retryAfter)
        case "PAUSED": return postpone(id, "网站暂时不能接收，稍后自动补传", 3600)
        // 登录的不是原来那个人。什么都没传出去，等原来的人登录回来自己接着传。
        case "ACCOUNT", "RECORDING_OWNER_CHANGED": return waitForLogin(id)
        case "DELETED": return goneFromSite(id)
        case "NOT_FOUND" where store.read(id)?.created == true: return goneFromSite(id)
        default: break
        }
        switch refusal.status {
        case 401: waitForLogin(id)
        case 403, 404: block(id, "请用原账号打开录音库后再试")
        case 408, 425, 429, 500...: postpone(id, "网站暂时忙，稍后自动补传", refusal.retryAfter)
        default: block(id, "网站未接收，请保留手机原声并重试")
        }
    }

    private func waitForLogin(_ id: String) {
        waitingForLogin.insert(id)
        _ = try? store.update(id) {
            $0.error = "请用原账号打开录音库后再试"
            $0.retry = false
        }
    }

    /// 人已经在网站上删了它。手机里的原声留着，由人决定。要是本来就在删，那就一起删掉。
    private func goneFromSite(_ id: String) {
        if store.read(id)?.deleting == true { try? store.clear(id) } else {
            _ = try? store.update(id) { $0.site = false }
            block(id, "网站已删除，请在最近删除找回或确认删除手机原声")
        }
    }

    /// 过一会儿自己再试，越等越久，最长半小时多一点。
    private func postpone(_ id: String, _ reason: String, _ atLeast: Int = 0) {
        let time = now()
        _ = try? store.update(id) {
            $0.attempt = min(7, $0.attempt + 1)
            $0.next = time + max(atLeast, 15 << $0.attempt) * 1000
            $0.error = reason
            $0.retry = false
            $0.blocked = false
        }
    }

    /// 自己再试也没用，等人点“重试”。
    private func block(_ id: String, _ reason: String) {
        _ = try? store.update(id) {
            $0.error = reason
            $0.retry = false
            $0.blocked = true
            $0.next = 0
        }
    }

    /// 每次动手前都重新看一眼：还是不是这个人的，有没有改主意。
    private func current(_ id: String, deleting: Bool) throws -> Take {
        guard let take = store.read(id), store.owns(take), take.deleting == deleting else { throw Refusal(code: "CANCELED", status: 0) }
        return take
    }

    private func sync(_ id: String, deleting: Bool) async throws {
        let pass = try await authorize(try current(id, deleting: deleting))
        guard try await register(id, deleting, pass) else { return }
        if deleting { return try await remove(id, pass) }
        var take = try current(id, deleting: false)
        while take.sent < take.parts.count {
            let part = take.parts[take.sent]
            try await send(take, part, number: take.sent + 1, pass)
            _ = try current(id, deleting: false)
            take = try store.update(id) {
                $0.sent += 1
                $0.block = 0
                $0.uploaded = part.start + part.duration
                $0.attempt = 0
                $0.next = 0
                $0.error = ""
            }
            changed(id)
        }
        try await conclude(id, pass)
    }

    /// 现在登录的，必须正好是开录的那个人、同一份授权。对不上就一个字节也不传。
    private func authorize(_ take: Take) async throws -> SiteClient.Pass {
        guard let login = await cookie(), !login.isEmpty else { throw Refusal(code: "LOGIN_REQUIRED", status: 401) }
        var pass = SiteClient.Pass(cookie: login)
        let me = try await site.call("GET", "/auth/me", pass: pass)
        let scope = me.text("recordingScope"), shared = me.flag("publicBusiness")
        guard me.flag("login"), scope.wholeMatch(of: /[0-9a-f]{64}/) != nil else { throw Refusal(code: "LOGIN_REQUIRED", status: 401) }
        pass.recordingScope = scope
        // 网站暂时关了手机长录音，过一小时再问。
        guard let grant = try await site.call("GET", "/recordings/enabled", pass: pass).part("lecture") else { throw Refusal(code: "PAUSED", status: 503) }
        guard grant.number("max_ms") == TakeStore.longest, grant.flag("public") == shared,
              Self.owner(origin: site.origin, account: me.text("id"), recordingScope: scope, grant: grant.text("scope")) == take.owner else {
            throw Refusal(code: "ACCOUNT", status: 403)
        }
        pass.csrf = shared ? "" : me.text("csrfToken")
        return pass
    }

    static func owner(origin: String, account: String, recordingScope: String, grant: String) -> String {
        [origin, account, recordingScope, grant].joined(separator: "/")
    }

    /// 在网站上建一条。回执丢了也不会建两条：编号是手机定的，先去问有没有。返回 false 表示已经没事可做。
    private func register(_ id: String, _ deleting: Bool, _ pass: SiteClient.Pass) async throws -> Bool {
        let take = try current(id, deleting: deleting)
        guard !take.created else { return true }
        var remote: Reply?
        if take.attempted {
            do { remote = try await site.call("GET", "/recordings/" + id, pass: pass) }
            catch let refusal as Refusal where refusal.status == 404 && refusal.code == "NOT_FOUND" {}
        }
        if remote == nil {
            _ = try current(id, deleting: deleting)
            // 网站上根本没有，手机里的删掉就完了。
            if deleting {
                try store.clear(id)
                return false
            }
            try store.update(id) { $0.attempted = true }
            remote = try await site.call("POST", "/recordings", pass: pass, json: [
                "id": id, "source": "app", "mode": take.mode.rawValue, "native_lecture": take.mode == .long, "title": take.title,
                "duration_ms": 0, "started_at": take.startedAt])
        }
        guard let remote, remote.text("id") == id, remote.number("started_at") == take.startedAt else { throw Refusal(code: "CONFLICT", status: 409) }
        _ = try current(id, deleting: deleting)
        if deleting, remote.number("deleted_at") > 0 {
            try store.clear(id)
            return false
        }
        guard remote.text("source") == "app", remote.text("mode") == take.mode.rawValue, remote.isNull("deleted_at") else {
            throw Refusal(code: "CONFLICT", status: 409)
        }
        try store.update(id) {
            $0.created = true
            $0.version = max(1, remote.number("version"))
        }
        return true
    }

    private func send(_ take: Take, _ part: Take.Part, number: Int, _ pass: SiteClient.Pass) async throws {
        let file = store.audio(take.id, number)
        guard let bytes = try? Data(contentsOf: file, options: .mappedIfSafe), bytes.count == part.size, TakeStore.sha(bytes) == part.sha else {
            throw Refusal(code: "LOCAL_FILE", status: 409)
        }
        let path = "/recordings/\(take.id)/segments/\(number)"
        var headers = ["Content-Type": "audio/mp4", "X-Audio-Sha256": part.sha, "X-Audio-Bytes": String(part.size),
                       "X-Segment-Start-Ms": String(part.start), "X-Segment-Duration-Ms": String(part.duration), "X-Recording-Continues": "1"]
        do {
            // 和网页、安卓版一样：先一小块一小块放好，再整份交一次，由网站核对。每块都记账，断了从那一块接。
            if part.size > Self.block {
                for index in take.block..<(part.size + Self.block - 1) / Self.block {
                    let start = bytes.startIndex + index * Self.block
                    _ = try await site.call("PUT", path + "/parts/\(index)", pass: pass, bytes: Data(bytes[start..<min(start + Self.block, bytes.endIndex)]), headers: headers)
                    _ = try current(take.id, deleting: false)
                    try store.update(take.id) { $0.block = index + 1 }
                    changed(take.id)
                }
                headers["X-Audio-Staged"] = "1"
            }
            // 日记是收到就转文字，网站最多要三分钟才回话。
            let receipt = try await site.call("PUT", path, pass: pass, file: file, headers: headers, patience: 200)
            // 只认写得清清楚楚的回执：就是这一段，起止都对，已经处理完。
            guard receipt.text("id") == take.id, receipt.list("segments").contains(where: { Self.matches($0, part, number) }) else {
                throw URLError(.cannotParseResponse)
            }
        } catch let refusal as Refusal where refusal.code == "AUDIO_INCOMPLETE" {
            // 网站少了前面的段，或者这一段的小块没齐：看它实际有几段，从那里从头补。
            try store.update(take.id) { $0.block = 0 }
            let remote = try await site.call("GET", "/recordings/" + take.id, pass: pass).list("segments")
            let have = take.parts.indices.prefix { index in remote.contains { Self.matches($0, take.parts[index], index + 1) } }.count
            if have < take.sent { try store.update(take.id) { $0.sent = have } }
            throw refusal
        }
    }

    /// 网站定的小块大小。
    static let block = 65_536

    private static func matches(_ segment: Reply, _ part: Take.Part, _ number: Int) -> Bool {
        segment.number("seq") == number && ["done", "failed"].contains(segment.text("status"))
            && segment.number("start_ms") == part.start && segment.number("duration_ms") == part.duration
    }

    // MARK: 收尾、归档和删除

    private func conclude(_ id: String, _ pass: SiteClient.Pass) async throws {
        let take = try current(id, deleting: false)
        let path = "/recordings/" + id
        let files = ["X-Recording-Files": String(take.sent)]
        var remote: Reply
        if take.site {
            remote = try await site.call("GET", path, pass: pass)
            guard remote.text("id") == id, remote.number("started_at") == take.startedAt else { throw Refusal(code: "CONFLICT", status: 409) }
            _ = try current(id, deleting: false)
            guard remote.isNull("deleted_at") else {
                try store.update(id) {
                    $0.site = false
                    $0.blocked = true
                    $0.error = "网站已删除，请在最近删除找回或确认删除手机原声"
                }
                return
            }
            if archived(take, remote) { return try store.clear(id) }
            try store.update(id) { $0.version = max(1, remote.number("version")) }
            if remote.text("status") == "failed", remote.isNull("confirmation"), take.retry || remote.text("error").contains("免费") {
                remote = try await retry(remote, path, pass)
            }
        } else {
            remote = try await site.call("POST", path + "/finish", pass: pass, headers: files.merging(["Prefer": "respond-async"]) { $1 })
        }
        if remote.text("status") == "organizing" {
            remote = try await site.call("POST", path + "/finish", pass: pass, headers: files.merging(["Prefer": "return=minimal"]) { $1 })
        }
        guard remote.text("id") == id, ["failed", "done"].contains(remote.text("status")) else { throw URLError(.cannotParseResponse) }
        _ = try current(id, deleting: false)
        let status = remote.text("status"), label = remote.text("status_label"), later = now() + 3_600_000
        try store.update(id) {
            $0.site = true
            $0.status = status
            $0.label = label
            $0.error = ""
            $0.retry = false
            $0.attempt = 0
            // 之后每小时问一次归档好了没有，不频繁去催转写。
            $0.next = later
        }
    }

    /// 网站上的原声已经进了云盘，段数、时长都和手机里一致。
    private func archived(_ take: Take, _ remote: Reply) -> Bool {
        let whole = remote.number("duration_ms") == take.saved
        if take.mode == .note, remote.text("audio_store") == "buffer" {
            return whole && remote.number("segment_count") == 1 && remote.number("audio_bytes") == take.parts.first?.size
        }
        return whole && remote.text("drive_state") == "done" && remote.text("audio_store") == "drive" && !remote.text("drive_path").isEmpty
            && remote.number("segment_count") == take.sent
    }

    private func retry(_ remote: Reply, _ path: String, _ pass: SiteClient.Pass) async throws -> Reply {
        var latest = remote, retried = false
        for (index, segment) in remote.list("segments").enumerated() where segment.text("status") == "failed" {
            latest = try await site.call("POST", path + "/retry/\(segment.number("seq"))", pass: pass)
            retried = true
            let now = latest.list("segments")
            if now.indices.contains(index), now[index].text("status") == "failed" { break }
        }
        return retried ? latest : try await site.call("POST", path + "/retry", pass: pass)
    }

    private func remove(_ id: String, _ pass: SiteClient.Pass) async throws {
        let take = try current(id, deleting: true), path = "/recordings/" + id
        var remote = try await site.call("GET", path, pass: pass)
        if remote.isNull("deleted_at") {
            let known = take.deleteVersion > 0 ? take.deleteVersion : take.version
            guard known == remote.number("version") else {
                try store.update(id) { $0.version = max(1, remote.number("version")) }
                throw Refusal(code: "VERSION_CONFLICT", status: 409)
            }
            _ = try current(id, deleting: true)
            remote = try await site.call("DELETE", path, pass: pass, json: ["version": known])
        }
        guard remote.text("id") == id, remote.number("deleted_at") > 0 else { throw URLError(.cannotParseResponse) }
        _ = try current(id, deleting: true)
        try store.clear(id)
    }
}
