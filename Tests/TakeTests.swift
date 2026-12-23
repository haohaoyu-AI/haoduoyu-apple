import AVFAudio
import os
import XCTest

final class TakeTests: FolderTestCase {
    private let id = "11111111-2222-4333-8444-555555555555"
    private let me = "https://haoduoyu.test/public-business/" + String(repeating: "a", count: 64) + "/scope"

    private func openStore() throws -> TakeStore {
        let store = try TakeStore(root: folder.appending(path: "takes"))
        try store.setOwner(me)
        return store
    }

    /// 录一段，等它收好尾，返回怎么结束的。
    private func record(_ sound: [AVAudioPCMBuffer], into store: TakeStore, _ id: String, stopping: Bool = true) throws -> TakeWriter.Ending? {
        let ending = OSAllocatedUnfairLock<TakeWriter.Ending?>(initialState: nil)
        let done = expectation(description: "收尾")
        let writer = try TakeWriter(store: store, id: id) { result in
            ending.withLock { $0 = result }
            done.fulfill()
        }
        for block in sound { writer.hear(block) }
        if stopping { writer.stop() }
        wait(for: [done], timeout: 60)
        return ending.withLock { $0 }
    }

    private func assertContinuous(_ take: Take, file: StaticString = #filePath, line: UInt = #line) {
        var end = 0
        for part in take.parts {
            XCTAssertEqual(part.start, end, file: file, line: line)
            end += part.duration
        }
        XCTAssertEqual(take.saved, end, file: file, line: line)
    }

    func testElevenMinutesBecomeThreePlayableParts() throws {
        let store = try openStore()
        try store.create(id, title: "", at: Date(timeIntervalSince1970: 1_798_000_000))
        XCTAssertEqual(try record(tone(440, seconds: 660, block: 8000), into: store, id), .asked)
        let take = try XCTUnwrap(store.read(id))
        XCTAssertEqual(take.parts.map(\.duration), [300_000, 300_000, 60_000])
        assertContinuous(take)
        var heard = 0.0
        for number in 1...3 {
            let sound = try listen(to: store.audio(id, number))
            XCTAssertEqual(sound.hertz, 440, accuracy: 2)
            heard += sound.seconds
            XCTAssertEqual(TakeStore.sha(try Data(contentsOf: store.audio(id, number))), take.parts[number - 1].sha)
            XCTAssertEqual(try Data(contentsOf: store.audio(id, number)).count, take.parts[number - 1].size)
            XCTAssertFalse(FileManager.default.fileExists(atPath: store.journal(id, number).path))
        }
        XCTAssertEqual(heard, 660, accuracy: 0.4)
        XCTAssertFalse(take.ended, "暂停不等于结束")
    }

    func testPausingAndContinuingKeepsOneTimeline() throws {
        let store = try openStore()
        try store.create(id, title: "")
        for _ in 1...3 { XCTAssertEqual(try record(tone(300, seconds: 4), into: store, id), .asked) }
        let take = try XCTUnwrap(store.read(id))
        XCTAssertEqual(take.parts.map(\.duration), [4000, 4000, 4000])
        assertContinuous(take)
    }

    /// App 在第 8 分钟被杀：没收尾、没封最后一段。重新打开后，声音都要在。
    func testBeingKilledLosesAtMostTheLastSecond() throws {
        let store = try openStore()
        try store.create(id, title: "")
        let writer = try TakeWriter(store: store, id: id) { _ in XCTFail("被杀的录音不会收尾") }
        for block in tone(440, seconds: 480, block: 8000) { writer.hear(block) }
        while writer.progress.elapsed < 480_000 { usleep(20_000) }

        let next = try TakeStore(root: folder.appending(path: "takes"))
        XCTAssertEqual(next.owner, me, "主人也要记得")
        try next.recover(id)
        let take = try XCTUnwrap(next.read(id))
        XCTAssertEqual(take.parts.count, 2)
        XCTAssertGreaterThan(take.saved, 479_000)
        XCTAssertFalse(take.ended)
        XCTAssertEqual(take.tip, "上次中断，已保留录音。请点继续或结束。")
        assertContinuous(take)
        XCTAssertEqual(try listen(to: next.audio(id, 2)).hertz, 440, accuracy: 2)
        // 救回来以后还能接着录。
        XCTAssertEqual(try record(tone(440, seconds: 5), into: next, id), .asked)
        XCTAssertEqual(next.read(id)?.parts.count, 3)
        _ = writer
    }

    /// 封文件的四个断点：文件在、账没记；账记了、流水账没删；只有流水账；流水账只剩半个包。
    func testRecoveryAcceptsEveryPlaceSealingCanStop() throws {
        let store = try openStore()
        try store.create(id, title: "")
        XCTAssertEqual(try record(tone(440, seconds: 10), into: store, id), .asked)
        let sealed = try XCTUnwrap(store.read(id)), sound = try Data(contentsOf: store.audio(id, 1))

        try store.update(id) { $0.parts = []; $0.saved = 0 }
        try store.recover(id)
        XCTAssertEqual(store.read(id)?.parts.first?.sha, sealed.parts[0].sha)
        XCTAssertEqual(Double(store.read(id)!.saved), 10_000, accuracy: 300)

        try Data([0, 0, 1]).write(to: store.journal(id, 2))
        try store.recover(id)
        XCTAssertEqual(store.read(id)?.parts.count, 1, "半个包不算一段")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.journal(id, 2).path), "挪开了，不挡着接着录")
        XCTAssertEqual(try record(tone(440, seconds: 2), into: store, id), .asked)
        XCTAssertEqual(store.read(id)?.parts.count, 2)
        XCTAssertEqual(try Data(contentsOf: store.audio(id, 1)), sound, "封好的文件一个字节都不能变")
    }

    /// 恰好在满 5 分钟前后停下：下一段只有一两个包，系统放不出来。不能因为它，让整条录音结束不了、又挡住后面的。
    func testStoppingRightAtTheFiveMinuteMarkCanAlwaysBeFinished() throws {
        let store = try openStore()
        for (index, seconds) in [299.92, 299.97, 300.02].enumerated() {
            let id = "1111111\(index)-2222-4333-8444-555555555555"
            try store.create(id, title: "")
            XCTAssertEqual(try record(tone(440, seconds: seconds, block: 1600), into: store, id), .asked, "\(seconds)")
            try store.recover(id)
            try store.end(id)
            let take = try XCTUnwrap(store.read(id))
            XCTAssertTrue(take.ended)
            XCTAssertEqual(Double(take.saved), seconds * 1000, accuracy: 140, "\(seconds)")
            assertContinuous(take)
            XCTAssertNil(store.current, "结束了就不能再挡着下一条")
        }
    }

    func testFinishInterruptedByAKillIsCompletedOnTheNextOpen() throws {
        let store = try openStore()
        try store.create(id, title: "")
        XCTAssertEqual(try record(tone(440, seconds: 3), into: store, id), .asked)
        try store.update(id) { $0.finishing = true }
        try store.recover(id)
        XCTAssertEqual(store.read(id)?.ended, true)
        XCTAssertEqual(store.read(id)?.error, "")
        XCTAssertNil(store.current)
    }

    func testThreeHoursIsTheEnd() throws {
        let store = try openStore()
        try store.create(id, title: "")
        let long = TakeStore.longest - 7000
        try store.update(id) {
            $0.parts = (0..<35).map { Take.Part(start: $0 * 300_000, duration: 300_000, sha: "", size: 0) } + [Take.Part(start: 10_500_000, duration: 293_000, sha: "", size: 0)]
            $0.saved = long
        }
        XCTAssertEqual(try record(tone(440, seconds: 12), into: store, id, stopping: false), .full)
        let take = try XCTUnwrap(store.read(id))
        XCTAssertEqual(take.saved, TakeStore.longest)
        XCTAssertTrue(TakeStore.isFull(take))
        XCTAssertThrowsError(try TakeWriter(store: store, id: id) { _ in })
    }

    /// 录到一半写不进磁盘：如实报告，已经录下的一点不丢，腾出空间后救得回来。
    func testAFullDiskStopsTheRecordingWithoutLosingWhatWasHeard() throws {
        let store = try openStore()
        try store.create(id, title: "")
        let ending = OSAllocatedUnfairLock<TakeWriter.Ending?>(initialState: nil)
        let done = expectation(description: "收尾")
        let writer = try TakeWriter(store: store, id: id) { result in
            ending.withLock { $0 = result }
            done.fulfill()
        }
        let sound = tone(440, seconds: 320, block: 8000)
        for block in sound.prefix(400) { writer.hear(block) }
        while writer.progress.elapsed < 200_000 { usleep(20_000) }
        let home = store.audio(id, 1).deletingLastPathComponent().path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: home)
        for block in sound.dropFirst(400) { writer.hear(block) }
        wait(for: [done], timeout: 60)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: home)
        XCTAssertEqual(ending.withLock { $0 }, .problem("录音中断，检查麦克风和可用空间后可继续"))
        XCTAssertEqual(store.read(id)?.saved, 0)
        try store.recover(id)
        XCTAssertEqual(Double(store.read(id)!.saved), 300_000, accuracy: 300)
        XCTAssertEqual(try listen(to: store.audio(id, 1)).hertz, 440, accuracy: 2)
    }

    func testOnlyAFinishedTakeCanBeClassified() throws {
        let store = try openStore()
        try store.create(id, title: "")
        XCTAssertThrowsError(try store.create("22222222-2222-4333-8444-555555555555", title: ""), "一次只能录一条")
        XCTAssertEqual(try record(tone(440, seconds: 2), into: store, id), .asked)
        XCTAssertFalse(try store.choose(id, .long))
        try store.end(id)
        XCTAssertFalse(try store.choose(id, .note))
        XCTAssertTrue(try store.choose(id, .diary))
        XCTAssertFalse(try store.choose(id, .long), "选过就不能再改")
        XCTAssertEqual(store.read(id)?.mode, .diary)
    }

    func testAnotherAccountSeesAndTouchesNothing() throws {
        let store = try openStore()
        try store.create(id, title: "")
        XCTAssertEqual(try record(tone(440, seconds: 2), into: store, id), .asked)
        try store.end(id)
        for someone in ["https://haoduoyu.test/other/" + String(repeating: "b", count: 64) + "/scope", ""] {
            try store.setOwner(someone)
            XCTAssertTrue(store.mine().isEmpty)
            XCTAssertFalse(store.owns(store.read(id)))
            XCTAssertFalse(try store.choose(id, .long))
            XCTAssertFalse(try store.requestRetry(id))
            try store.requestDelete(id, version: 1)
            XCTAssertNotNil(store.read(id))
        }
        try store.setOwner(me)
        XCTAssertEqual(store.mine().map(\.id), [id])
    }

    func testDeletingWaitsForTheSiteOnceItMayKnowTheTake() throws {
        let store = try openStore()
        try store.create(id, title: "")
        XCTAssertEqual(try record(tone(440, seconds: 2), into: store, id), .asked)
        try store.end(id)
        try store.update(id) { $0.attempted = true; $0.mode = .long }
        try store.requestDelete(id, version: 3)
        XCTAssertEqual(store.read(id)?.deleting, true)
        XCTAssertEqual(store.read(id)?.deleteVersion, 3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.audio(id, 1).path), "网站没确认之前，原声不能先没了")

        try store.update(id) { $0.attempted = false }
        try store.requestDelete(id, version: 3)
        XCTAssertNil(store.read(id))
    }

    func testOldRecordsWithoutNewFieldsStillOpen() throws {
        let store = try openStore()
        try store.create(id, title: "课")
        let old = #"{"id":"\#(id)","owner":"\#(me)","title":"课","startedAt":5,"businessDay":"2026-12-23","saved":9}"#
        try Data(old.utf8).write(to: store.audio(id, 1).deletingLastPathComponent().appending(path: "state.json"))
        let take = try XCTUnwrap(store.read(id))
        XCTAssertEqual(take.saved, 9)
        XCTAssertEqual(take.mode, .pick)
        XCTAssertEqual(take.version, 1)
    }

    func testBeijingDayIgnoresTheTimeZoneOfThePhone() {
        XCTAssertEqual(Beijing.day(Date(timeIntervalSince1970: 1_798_041_599)), "2026-12-23")
        XCTAssertEqual(Beijing.day(Date(timeIntervalSince1970: 1_798_041_600)), "2026-12-24")
    }

    func testStrangeIdentifiersNeverReachTheDisk() throws {
        let store = try openStore()
        for bad in ["", "..", "../../x", "ABC", id + "/x", id.uppercased() + "Z"] {
            XCTAssertNil(store.read(bad))
            XCTAssertThrowsError(try store.create(bad, title: ""))
        }
    }

    func testLevelIgnoresAConstantOffset() {
        let quiet = AVAudioPCMBuffer(pcmFormat: AACEncoder.pcm, frameCapacity: 1000)!
        quiet.frameLength = 1000
        for index in 0..<1000 { quiet.int16ChannelData![0][index] = 500 }
        XCTAssertEqual(TakeWriter.level(quiet), 0)
        XCTAssertEqual(Double(TakeWriter.level(tone(440, seconds: 0.05, block: 800)[0])), 12_000 / 2.0.squareRoot(), accuracy: 200)
    }
}
