import os
import XCTest

final class UploaderTests: FolderTestCase {
    private let id = "11111111-2222-4333-8444-555555555555"
    private var store: TakeStore!
    private var site: FakeSite!
    private var clock: OSAllocatedUnfairLock<Int>!
    private var login: OSAllocatedUnfairLock<String?>!

    override func setUpWithError() throws {
        try super.setUpWithError()
        store = try TakeStore(root: folder.appending(path: "takes"))
        try store.setOwner(FakeSite.owner)
        site = FakeSite()
        clock = OSAllocatedUnfairLock(initialState: 1_000_000)
        login = OSAllocatedUnfairLock(initialState: "matrix_session=ok")
    }

    private func makeUploader() -> Uploader {
        let site = self.site!, clock = self.clock!, login = self.login!
        return Uploader(store: store, site: SiteClient(origin: FakeSite.origin) { try site.answer($0, $1) },
                        cookie: { login.withLock { $0 } }, now: { clock.withLock { $0 } })
    }

    /// 直接放好几段封好的声音，不经过录音。big：压出来要够大，得分成几小块传。
    private func put(_ id: String, seconds: [Double], mode: Take.Mode? = .long, at time: Double = 1_798_000_000, big: Bool = false) throws {
        try store.create(id, title: "课", at: Date(timeIntervalSince1970: time))
        for (index, length) in seconds.enumerated() {
            let encoder = try AACEncoder()
            let sound = big ? hiss(seconds: length) : tone(300 + Double(index) * 50, seconds: length)
            let packets = try sound.flatMap { try encoder.encode($0) } + encoder.encode(nil)
            try store.seal(id, packets: packets, duration: Int(length * 1000))
        }
        try store.end(id)
        if let mode { XCTAssertTrue(try store.choose(id, mode)) }
    }

    func testALongRecordingArrivesWholeAndIsKeptUntilArchived() async throws {
        try put(id, seconds: [3, 3, 2])
        let uploader = makeUploader()
        await uploader.wake()
        let row = try XCTUnwrap(site.rows[id])
        XCTAssertEqual(row.segments.map(\.duration), [3000, 3000, 2000])
        XCTAssertTrue(row.lecture)
        XCTAssertEqual(row.status, "done")
        XCTAssertEqual(site.log, ["GET /auth/me", "GET /recordings/enabled", "POST /recordings", "PUT /recordings/\(id)/segments/1",
                                  "PUT /recordings/\(id)/segments/2", "PUT /recordings/\(id)/segments/3", "POST /recordings/\(id)/finish", "POST /recordings/\(id)/finish"])
        let take = try XCTUnwrap(store.read(id))
        XCTAssertTrue(take.site)
        XCTAssertEqual(take.uploaded, 8000)
        XCTAssertEqual(take.label, "已转成文字")

        // 一小时内不再打扰网站。到点去问，还没归档就继续留着。
        await uploader.wake()
        XCTAssertEqual(site.log.count, 8)
        clock.withLock { $0 += 3_600_001 }
        await uploader.wake()
        XCTAssertNotNil(store.read(id))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.audio(id, 3).path))

        site.rows[id]?.archived = true
        clock.withLock { $0 += 3_600_001 }
        await uploader.wake()
        XCTAssertNil(store.read(id), "网站确认进了云盘，手机里的才删")
    }

    func testNothingIsSentBeforeAKindIsChosen() async throws {
        try put(id, seconds: [2], mode: nil)
        await makeUploader().wake()
        XCTAssertEqual(site.log, [])
    }

    func testADiaryIsNotSentAsALecture() async throws {
        try put(id, seconds: [2], mode: .diary)
        await makeUploader().wake()
        XCTAssertEqual(site.rows[id]?.mode, "diary")
        XCTAssertEqual(site.rows[id]?.lecture, false)
        XCTAssertEqual(store.read(id)?.site, true)
    }

    func testALostReplyNeverCreatesTheRecordingTwice() async throws {
        try put(id, seconds: [2, 2])
        site.losesReplyOnce = ["POST /recordings", "PUT /recordings/\(id)/segments/2", "POST /recordings/\(id)/finish"]
        let uploader = makeUploader()
        for _ in 1...6 {
            await uploader.wake()
            clock.withLock { $0 += 3_000_000 }
        }
        XCTAssertEqual(site.log.filter { $0 == "POST /recordings" }.count, 1)
        XCTAssertEqual(site.rows[id]?.segments.count, 2)
        XCTAssertEqual(store.read(id)?.site, true)
        XCTAssertEqual(store.read(id)?.error, "")
    }

    func testABusySiteIsRetriedLaterFromTheSamePart() async throws {
        try put(id, seconds: [2, 2])
        site.trouble = { $0.hasSuffix("segments/2") ? (503, "", "100") : nil }
        let uploader = makeUploader()
        await uploader.wake()
        var take = try XCTUnwrap(store.read(id))
        XCTAssertEqual(take.sent, 1)
        XCTAssertEqual(take.next, 1_000_000 + 100_000, "网站说等多久就等多久")
        XCTAssertEqual(take.error, "网站暂时忙，稍后自动补传")
        XCTAssertFalse(take.blocked)
        let next = await uploader.nextTime()
        XCTAssertEqual(next, take.next)
        let before = site.log.count
        await uploader.wake()
        XCTAssertEqual(site.log.count, before, "没到时间不去试")

        site.trouble = { _ in nil }
        let due = take.next
        clock.withLock { $0 = due }
        await uploader.wake()
        XCTAssertEqual(site.log.filter { $0.hasSuffix("segments/1") }.count, 1)
        take = try XCTUnwrap(store.read(id))
        XCTAssertTrue(take.site)
        XCTAssertEqual(take.attempt, 0)
    }

    func testWaitsGrowButNeverForever() async throws {
        try put(id, seconds: [2])
        site.trouble = { _ in (500, "", nil) }
        let uploader = makeUploader()
        var waits: [Int] = []
        for _ in 1...9 {
            await uploader.wake()
            let next = store.read(id)!.next
            waits.append((next - clock.withLock { $0 }) / 1000)
            clock.withLock { $0 = next }
        }
        XCTAssertEqual(waits, [30, 60, 120, 240, 480, 960, 1920, 1920, 1920])
    }

    func testAnExpiredLoginWaitsForTheNextSignIn() async throws {
        try put(id, seconds: [2])
        site.signedIn = false
        let uploader = makeUploader()
        await uploader.wake()
        XCTAssertEqual(store.read(id)?.blocked, false)
        let before = site.log.count
        await uploader.wake()
        XCTAssertEqual(site.log.count, before)
        site.signedIn = true
        await uploader.signedIn()
        XCTAssertEqual(store.read(id)?.site, true)
    }

    func testNoCookieMeansNoRequestAtAll() async throws {
        try put(id, seconds: [2])
        login.withLock { $0 = nil }
        await makeUploader().wake()
        XCTAssertEqual(site.log, [])
        XCTAssertEqual(store.read(id)?.error, "请用原账号打开录音库后再试")
    }

    /// 最怕的事之一：传到别人名下。身份对不上时，一个字节都不能出去。
    func testAnotherPersonsLoginNeverReceivesTheRecording() async throws {
        try put(id, seconds: [2])
        site.scope = String(repeating: "b", count: 64)
        await makeUploader().wake()
        XCTAssertEqual(site.log, ["GET /auth/me", "GET /recordings/enabled"])
        XCTAssertEqual(site.rows.count, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.audio(id, 1).path))

        // 原来的人登录回来，不用点什么，自己接着传。
        site.scope = FakeSite.scope
        await makeUploader().signedIn()
        XCTAssertEqual(store.read(id)?.site, true)
    }

    /// 叫的人手里拿着系统给的后台时间，早返回就等于早还回去：不管谁叫，都要等真的传完。
    func testEveryCallerWaitsUntilTheSoundIsUp() async throws {
        try put(id, seconds: [2, 2])
        let uploader = makeUploader(), store = self.store!, id = self.id
        await withTaskGroup(of: Bool.self) { group in
            for _ in 1...4 {
                group.addTask {
                    await uploader.wake()
                    return store.read(id)?.site == true
                }
            }
            for await arrived in group { XCTAssertTrue(arrived, "没传完就回来了") }
        }
        XCTAssertEqual(site.log.filter { $0 == "POST /recordings" }.count, 1)
    }

    /// 传到一半，人在网站上把它删了：说清楚，手机里的留着。
    func testARecordingDeletedOnTheSiteWhileItIsBeingSent() async throws {
        try put(id, seconds: [2, 2])
        site.trouble = { $0.hasSuffix("segments/2") ? (409, "DELETED", nil) : nil }
        await makeUploader().wake()
        XCTAssertEqual(store.read(id)?.error, "网站已删除，请在最近删除找回或确认删除手机原声")
        XCTAssertEqual(store.read(id)?.blocked, true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.audio(id, 2).path))
    }

    /// 手机一点空间都没有：记不下“过一会儿再试”，也不能不停地重来。
    func testAFullPhoneDoesNotMakeTheUploaderSpin() async throws {
        try put(id, seconds: [2])
        let home = store.audio(id, 1).deletingLastPathComponent().path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: home)
        let uploader = makeUploader()
        await uploader.wake()
        let asked = site.log.count
        await uploader.wake()
        XCTAssertEqual(site.log.count, asked)
        let next = await uploader.nextTime()
        XCTAssertEqual(next, clock.withLock { $0 } + 60_000)
        // 腾出空间以后，到点接着传。
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: home)
        clock.withLock { $0 += 60_000 }
        await uploader.wake()
        XCTAssertEqual(store.read(id)?.site, true)
    }

    // MARK: 大文件分小块

    func testAFullPartGoesInBlocksAndResumesAtTheMissingOne() async throws {
        try put(id, seconds: [40], big: true)
        let size = try XCTUnwrap(store.read(id)?.parts.first?.size), count = (size + 65_535) / 65_536
        XCTAssertGreaterThan(count, 2, "压出来 \(size) 个字节，不够分块")
        site.trouble = { $0.hasSuffix("/parts/1") ? (503, "", nil) : nil }
        await makeUploader().wake()
        XCTAssertEqual(store.read(id)?.block, 1)

        site.trouble = { _ in nil }
        clock.withLock { $0 += 60_000 }
        await makeUploader().wake()
        XCTAssertEqual(site.log.filter { $0.hasSuffix("/parts/0") }.count, 1, "放好的小块不重传")
        XCTAssertEqual(site.log.filter { $0.hasSuffix("/parts/1") }.count, 2)
        XCTAssertEqual(site.log.filter { $0 == "PUT /recordings/\(id)/segments/1" }.count, 1)
        XCTAssertEqual(site.rows[id]?.segments.first?.bytes, size)
        XCTAssertEqual(store.read(id)?.site, true)
        XCTAssertEqual(store.read(id)?.block, 0)
    }

    func testBlocksTheSiteLostAreSentAgain() async throws {
        try put(id, seconds: [40], big: true)
        let site = self.site!, id = self.id
        site.before = { if $0 == "PUT /recordings/\(id)/segments/1" { site.rows[id]?.blocks["1/0"] = nil } }
        await makeUploader().wake()
        XCTAssertEqual(store.read(id)?.block, 0)
        XCTAssertEqual(store.read(id)?.site, false)
        site.before = { _ in }
        clock.withLock { $0 += 60_000 }
        await makeUploader().wake()
        XCTAssertEqual(store.read(id)?.site, true)
    }

    // MARK: 网站不收的几种情形

    func testAHotelLoginPageIsNotARefusal() async throws {
        try put(id, seconds: [2])
        site.hotel = true
        await makeUploader().wake()
        XCTAssertEqual(store.read(id)?.blocked, false)
        XCTAssertEqual(store.read(id)?.error, "上传未完成，稍后自动重试")
    }

    func testRecordingsSwitchedOffAtTheSiteAreAskedAgainInAnHour() async throws {
        try put(id, seconds: [2])
        site.paused = true
        await makeUploader().wake()
        let take = try XCTUnwrap(store.read(id))
        XCTAssertFalse(take.blocked)
        XCTAssertEqual(take.next, clock.withLock { $0 } + 3_600_000)
        XCTAssertEqual(site.log, ["GET /auth/me", "GET /recordings/enabled"])
    }

    func testARecordingRemovedForGoodAtTheSite() async throws {
        try put(id, seconds: [2])
        let uploader = makeUploader()
        await uploader.wake()
        site.rows[id] = nil
        clock.withLock { $0 += 3_600_001 }
        await uploader.wake()
        XCTAssertEqual(store.read(id)?.error, "网站已删除，请在最近删除找回或确认删除手机原声")
        XCTAssertEqual(store.read(id)?.blocked, true)
        // 人确认不要了：网站也没有，直接清掉手机里的。
        try store.requestDelete(id, version: 1)
        await uploader.wake()
        XCTAssertNil(store.read(id))
    }

    func testSigningOutInTheMiddleStopsAtOnce() async throws {
        try put(id, seconds: [2, 2, 2])
        let store = self.store!, id = self.id
        site.before = { if $0.hasSuffix("segments/2") { try? store.setOwner("") } }
        await makeUploader().wake()
        XCTAssertFalse(site.log.contains { $0.hasSuffix("segments/3") || $0.hasSuffix("finish") })
        try store.setOwner(FakeSite.owner)
        XCTAssertEqual(store.read(id)?.sent, 1, "没确认的那段下次重传，网站认得出是同一段")
        site.before = { _ in }
        await makeUploader().wake()
        XCTAssertEqual(store.read(id)?.site, true)
        XCTAssertEqual(site.rows[id]?.segments.count, 3)
    }

    func testAChangedLocalFileIsReportedAndNotSent() async throws {
        try put(id, seconds: [2])
        var bytes = try Data(contentsOf: store.audio(id, 1))
        bytes[bytes.count - 1] ^= 1
        try bytes.write(to: store.audio(id, 1))
        await makeUploader().wake()
        XCTAssertFalse(site.log.contains { $0.hasPrefix("PUT") })
        XCTAssertEqual(store.read(id)?.blocked, true)
        XCTAssertEqual(store.read(id)?.error, "网站未接收，请保留手机原声并重试")
        XCTAssertTrue(try store.requestRetry(id))
    }

    func testPartsTheSiteLostAreSentAgain() async throws {
        try put(id, seconds: [2, 2, 2])
        let site = self.site!, id = self.id
        let lost = OSAllocatedUnfairLock(initialState: false)
        site.before = { what in
            let first = lost.withLock { done in defer { if what.hasSuffix("segments/3") { done = true } }; return !done }
            if what.hasSuffix("segments/3"), first { site.rows[id]?.segments.removeLast() }
        }
        let uploader = makeUploader()
        await uploader.wake()
        XCTAssertEqual(store.read(id)?.sent, 1)
        clock.withLock { $0 += 60_000 }
        await uploader.wake()
        XCTAssertEqual(site.rows[id]?.segments.count, 3)
        XCTAssertEqual(store.read(id)?.site, true)
    }

    func testDeletingRemovesItEverywhereAndRespectsNewerVersions() async throws {
        try put(id, seconds: [2])
        let uploader = makeUploader()
        await uploader.wake()
        site.rows[id]?.version = 5
        try store.requestDelete(id, version: 1)
        await uploader.wake()
        XCTAssertEqual(site.rows[id]?.deletedAt, 0)
        XCTAssertEqual(store.read(id)?.error, "网站录音已更新，请核对后重新删除")
        XCTAssertEqual(store.read(id)?.deleting, false)

        try store.requestDelete(id, version: 5)
        await uploader.wake()
        XCTAssertEqual(site.rows[id]?.deletedAt, 99)
        XCTAssertNil(store.read(id))
    }

    func testARecordingDeletedOnTheSiteKeepsThePhoneCopy() async throws {
        try put(id, seconds: [2])
        let uploader = makeUploader()
        await uploader.wake()
        site.rows[id]?.deletedAt = 7
        clock.withLock { $0 += 3_600_001 }
        await uploader.wake()
        XCTAssertEqual(store.read(id)?.error, "网站已删除，请在最近删除找回或确认删除手机原声")
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.audio(id, 1).path))
    }

    func testOlderRecordingsGoFirstAndOneFailureDoesNotBlockTheOthers() async throws {
        let second = "22222222-2222-4333-8444-555555555555"
        try put(second, seconds: [2], at: 1_798_000_500)
        try put(id, seconds: [2], at: 1_798_000_000)
        let id = self.id
        site.trouble = { $0.contains(id) ? (500, "", nil) : nil }
        await makeUploader().wake()
        XCTAssertEqual(site.log.first { $0.hasPrefix("PUT") }, "PUT /recordings/\(id)/segments/1")
        XCTAssertEqual(store.read(second)?.site, true)
        XCTAssertEqual(store.read(id)?.site, false)
    }

    func testRetryAfterUnderstandsSecondsAndDates() {
        XCTAssertEqual(SiteClient.wait("120"), 120)
        XCTAssertEqual(SiteClient.wait("Wed, 23 Dec 2026 16:01:00 GMT", now: Date(timeIntervalSince1970: 1_798_041_600)), 60)
        XCTAssertEqual(SiteClient.wait("Wed, 23 Dec 2026 15:00:00 GMT", now: Date(timeIntervalSince1970: 1_798_041_600)), 0)
        XCTAssertEqual(SiteClient.wait("胡说"), 0)
        XCTAssertEqual(SiteClient.wait(nil), 0)
    }
}
