import Foundation
import Security

/// 小组件替主人读网站用的登录。小组件单独运行，碰不到网页里的登录，所以另存一份在钥匙串里，只在这台手机上，解锁过才读得到。
struct SiteLogin: Codable, Equatable, Sendable {
    let token: String
    /// 是谁的，网站给的固定标记。
    let owner: String
    /// 第几次登录。
    let epoch: Int
}

/// 存登录的地方。测试里换成内存。
struct LoginBox: Sendable {
    enum Found: Equatable, Sendable {
        case login(SiteLogin)
        case nothing
        /// 手机重启后还没解锁过，现在读不到。这不等于没登录。
        case notYet
    }

    var read: @Sendable () -> Found
    var write: @Sendable (SiteLogin) throws -> Void
    var clear: @Sendable () -> Void

    static func keychain(group: String, account: String) -> LoginBox {
        let item: @Sendable () -> [CFString: Any] = {
            [kSecClass: kSecClassGenericPassword, kSecAttrAccessGroup: group, kSecAttrService: "xyz.haoduoyu.site-session",
             kSecAttrAccount: account, kSecUseDataProtectionKeychain: true]
        }
        return LoginBox(read: {
            var found: CFTypeRef?
            let status = SecItemCopyMatching(item().merging([kSecReturnData: true]) { $1 } as CFDictionary, &found)
            if status == errSecInteractionNotAllowed { return .notYet }
            guard status == errSecSuccess, let data = found as? Data, let login = try? JSONDecoder().decode(SiteLogin.self, from: data) else { return .nothing }
            return .login(login)
        }, write: { login in
            SecItemDelete(item() as CFDictionary)
            let status = SecItemAdd(item().merging([kSecValueData: try JSONEncoder().encode(login),
                kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 } as CFDictionary, nil)
            guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        }, clear: { SecItemDelete(item() as CFDictionary) })
    }
}

/// App 和小组件共用的几份小文件。每次整个换掉，不加锁：被系统挂起时还占着锁的进程会被杀掉。
/// 内容文件的名字里带着第几次登录，退出以后才到的旧回答，写进去也没人看。
struct TodayFiles: Sendable {
    struct Gate: Codable, Equatable, Sendable {
        var epoch = 0
        var signedOut = true
        var owner = ""
    }

    let folder: URL

    init(folder: URL) {
        var home = folder, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try? home.setResourceValues(values)
        self.folder = home
    }

    private var gateFile: URL { folder.appending(path: "session.json") }
    private func contentFile(_ epoch: Int) -> URL { folder.appending(path: "today-\(epoch).json") }

    /// 是不是刚装好，一次都没登录过。
    var isNew: Bool { !FileManager.default.fileExists(atPath: gateFile.path) }

    /// nil 表示文件在、这会儿却读不到：手机重启后还没解锁过。这不等于没登录。
    var gate: Gate? {
        guard let data = try? Data(contentsOf: gateFile) else { return isNew ? Gate() : nil }
        return (try? JSONDecoder().decode(Gate.self, from: data)) ?? Gate()
    }
    func save(_ gate: Gate) throws { try write(gate, to: gateFile) }

    func content(_ epoch: Int) -> TodayContent { read(contentFile(epoch)) ?? TodayContent() }
    func save(_ content: TodayContent, _ epoch: Int) throws { try write(content, to: contentFile(epoch)) }

    /// 只留这一次登录的内容。epoch 是 nil 时一份不留。
    func sweep(keep epoch: Int?) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasPrefix("today-") && name != epoch.map({ contentFile($0).lastPathComponent }) {
            try? FileManager.default.removeItem(at: folder.appending(path: name))
        }
    }

    private func read<Value: Decodable>(_ file: URL) -> Value? { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Value.self, from: $0) } }

    private func write(_ value: some Encodable, to file: URL) throws {
        #if os(iOS)
        try JSONEncoder().encode(value).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try JSONEncoder().encode(value).write(to: file, options: .atomic)
        #endif
    }
}
