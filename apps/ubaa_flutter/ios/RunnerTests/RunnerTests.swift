import CryptoKit
import Flutter
import UIKit
import UserNotifications
import XCTest
@testable import Runner

/// 对齐 Android `WidgetScheduleTest.kt` 的选择逻辑合同。
final class ScheduleWidgetSelectionTests: XCTestCase {
    private func week(_ n: Int, start: String) -> WidgetWeek {
        let begin = try! LocalDate.parse(start)
        return WidgetWeek(
            serialNumber: n,
            name: "第\(n)周",
            startDate: begin,
            endDate: begin.adding(days: 6),
            arrangedList: [
                WidgetCourse(
                    courseName: "合成\(n)", dayOfWeek: 1, beginSection: 1, endSection: 2,
                    beginTime: "08:00", endTime: "09:35", placeName: "合成教室",
                    weeksAndTeachers: nil)
            ],
            times: [WidgetTimeSlot(section: 1, start: "08:00", end: nil)]
        )
    }

    private var semesters: [WidgetSemester] {
        [
            WidgetSemester(
                termCode: "term", updatedAt: "",
                weeks: [week(1, start: "2026-09-28"), week(2, start: "2026-10-05")],
                name: "term")
        ]
    }

    func test日期覆盖和明确周次遵循旧版() throws {
        let oct3 = try XCTUnwrap(LocalDate.parse("2026-10-03"))
        XCTAssertEqual(
            ScheduleWidgetParser.selectWeek(semesters: semesters, today: oct3)?.week.serialNumber,
            1)
        XCTAssertEqual(
            ScheduleWidgetParser.selectWeek(
                semesters: semesters, today: oct3, term: "term", number: 2
            )?.week.serialNumber,
            2)
        XCTAssertEqual(
            ScheduleWidgetParser.selectWeek(
                semesters: semesters, today: try XCTUnwrap(LocalDate.parse("2026-09-01"))
            )?.week.serialNumber,
            1)
        XCTAssertEqual(
            ScheduleWidgetParser.selectWeek(
                semesters: semesters, today: try XCTUnwrap(LocalDate.parse("2026-12-01"))
            )?.week.serialNumber,
            2)
    }

    func test未来三天跨周只返回对应日期课程() throws {
        let values = ScheduleWidgetParser.savedAgenda(
            semesters: semesters,
            today: try XCTUnwrap(LocalDate.parse("2026-10-03")), days: 3)
        XCTAssertEqual(values.map { $0.date.formatted() }, ["2026-10-05"])
        XCTAssertEqual(values.single?.course.courseName, "合成2")
        XCTAssertTrue(
            ScheduleWidgetParser.savedAgenda(
                semesters: semesters,
                today: try XCTUnwrap(LocalDate.parse("2026-12-01")), days: 3
            ).isEmpty)
    }
}

final class ScheduleWidgetParserTests: XCTestCase {
    private func snapshotJSON(day: Int = 1) -> [String: Any] {
        [
            "version": 1,
            "owner": "owner-1",
            "semesters": [
                [
                    "term": "2026-2027-1",
                    "name": "第一学期",
                    "updatedAt": "2026-11-15T12:00:00.000Z",
                    "weeks": [
                        [
                            "number": 1,
                            "name": "第1周",
                            "start": "2026-09-28",
                            "end": "2026-10-04",
                            "courses": [
                                [
                                    "name": "合成1",
                                    "day": day,
                                    "begin": 1,
                                    "end": 2,
                                    "startTime": "08:00",
                                    "endTime": "09:35",
                                    "place": "合成教室",
                                    "weeksAndTeachers": NSNull(),
                                ]
                            ],
                            "times": [
                                ["section": 1, "start": "08:00", "end": NSNull()]
                            ],
                        ]
                    ],
                ]
            ],
        ]
    }

    func test合法快照通过解析() throws {
        let parsed = try ScheduleWidgetParser.parseSnapshot(snapshotJSON())
        XCTAssertEqual(parsed.owner, "owner-1")
        XCTAssertEqual(parsed.semesters.single?.weeks.single?.arrangedList.single?.courseName, "合成1")
    }

    func test第二版保留原课表() throws {
        var raw = snapshotJSON()
        raw["version"] = 2
        raw["upNext"] = NSNull()
        let parsed = try ScheduleWidgetParser.parseSnapshot(raw)
        XCTAssertEqual(parsed.owner, "owner-1")
        XCTAssertEqual(parsed.semesters.single?.weeks.single?.arrangedList.single?.courseName, "合成1")
    }

    func test解析校验拒绝非法快照() {
        var badVersion = snapshotJSON()
        badVersion["version"] = 3
        XCTAssertThrowsError(try ScheduleWidgetParser.parseSnapshot(badVersion))
        let badDay = snapshotJSON(day: 8)
        XCTAssertThrowsError(try ScheduleWidgetParser.parseSnapshot(badDay))
        var emptyOwner = snapshotJSON()
        emptyOwner["owner"] = ""
        XCTAssertThrowsError(try ScheduleWidgetParser.parseSnapshot(emptyOwner))
    }
}

final class ScheduleWidgetStoreTests: XCTestCase {
    private func fixtureDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func threeWeekSnapshot(owner: String) -> [String: Any] {
        [
            "version": 1,
            "owner": owner,
            "semesters": [
                [
                    "term": "合成学期",
                    "name": "合成学期",
                    "updatedAt": "2026-11-15T12:00:00.000Z",
                    "weeks": [
                        [
                            "number": 1, "name": "第1周",
                            "start": "2026-11-09", "end": "2026-11-15",
                            "courses": [],
                            "times": [["section": 1, "start": "08:00", "end": NSNull()]],
                        ],
                        [
                            "number": 2, "name": "第2周",
                            "start": "2026-11-16", "end": "2026-11-22",
                            "courses": [],
                            "times": [["section": 1, "start": "08:00", "end": NSNull()]],
                        ],
                        [
                            "number": 3, "name": "第3周",
                            "start": "2026-11-23", "end": "2026-11-29",
                            "courses": [],
                            "times": [["section": 1, "start": "08:00", "end": NSNull()]],
                        ],
                    ],
                ]
            ],
        ]
    }

    func test首次写入与撤销清理遗留加密与偏移文件() throws {
        let directory = try fixtureDirectory()
        let legacyEnc = directory.appendingPathComponent("schedule-widgets.enc")
        let legacyKey = directory.appendingPathComponent("schedule-widgets.key")
        let legacyOffset = directory.appendingPathComponent("week-offset.json")
        let target = directory.appendingPathComponent("schedule-widgets.json")
        try Data([1, 2, 3]).write(to: legacyEnc)
        try Data(repeating: 9, count: 32).write(to: legacyKey)
        try Data("{}".utf8).write(to: legacyOffset)

        let store = ScheduleWidgetStore(directory: directory)
        let scope = try store.begin(owner: "合成甲")
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyEnc.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyKey.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyOffset.path))

        let snapshot: [String: Any] = ["version": 1, "owner": "合成甲", "semesters": []]
        XCTAssertTrue(try store.publish(scope: scope, snapshotJSON: snapshot))
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.path))
        let values = try target.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)

        try Data([4, 5, 6]).write(to: legacyEnc)
        _ = try store.begin(owner: nil)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyEnc.path))
        XCTAssertNil(store.readState().owner)
        XCTAssertFalse(try store.publish(scope: scope, snapshotJSON: snapshot))
    }

    func test删除副本失败返回存储错误且不请求刷新() throws {
        let directory = try fixtureDirectory()
        let store = Runner.ScheduleWidgetStore(directory: directory) { url in
            if url.lastPathComponent == "schedule-widgets.json",
               FileManager.default.fileExists(atPath: url.path) {
                throw CocoaError(.fileWriteNoPermission)
            }
            try FileManager.default.removeItem(at: url)
        }
        let scope = try store.begin(owner: "合成甲")
        let snapshot: [String: Any] = ["version": 1, "owner": "合成甲", "semesters": []]
        XCTAssertTrue(try store.publish(scope: scope, snapshotJSON: snapshot))
        let plugin = ScheduleWidgetPlugin(store: store, reload: { XCTFail("失败时不得请求刷新") })
        let reply = expectation(description: "撤销失败")
        plugin.handle(FlutterMethodCall(methodName: "begin", arguments: [:])) { value in
            XCTAssertEqual((value as? FlutterError)?.code, "widget_storage_failure")
            reply.fulfill()
        }
        wait(for: [reply], timeout: 3)
        XCTAssertEqual(store.readState().owner, "合成甲")
        XCTAssertFalse(try store.publish(scope: scope, snapshotJSON: snapshot))
    }

    func test发布代次与撤销语义() throws {
        let directory = try fixtureDirectory()
        let store = ScheduleWidgetStore(directory: directory)
        let reader = ScheduleWidgetStore(directory: directory)
        let target = directory.appendingPathComponent("schedule-widgets.json")
        let owner = "store-test-\(UUID().uuidString.prefix(8))"
        let snapshot: [String: Any] = [
            "version": 1,
            "owner": owner,
            "semesters": [
                [
                    "term": "t1",
                    "name": "学期",
                    "updatedAt": "2026-11-15T12:00:00.000Z",
                    "weeks": [
                        [
                            "number": 1,
                            "name": "第1周",
                            "start": "2026-09-28",
                            "end": "2026-10-04",
                            "courses": [[
                                "name": "合成1", "day": 1, "begin": 1, "end": 2,
                                "startTime": "08:00", "endTime": "09:35",
                                "place": "合成教室", "weeksAndTeachers": NSNull(),
                            ]],
                            "times": [["section": 1, "start": "08:00", "end": NSNull()]],
                        ]
                    ],
                ]
            ],
        ]
        // 新代次发布成功，读回一致。
        let scope = try store.begin(owner: owner)
        XCTAssertFalse(scope.isEmpty)
        XCTAssertTrue(try store.publish(scope: scope, snapshotJSON: snapshot))
        let read = reader.readState()
        XCTAssertEqual(read.owner, owner)
        XCTAssertEqual(read.snapshot?.semesters.single?.termCode, "t1")

        // 换账号后代次撤销：旧代次不能再发布。
        let newOwner = "\(owner)-other"
        let newScope = try store.begin(owner: newOwner)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        XCTAssertNil(reader.readState().owner)
        XCTAssertFalse(try store.publish(scope: scope, snapshotJSON: snapshot))
        XCTAssertFalse(try store.publish(scope: newScope, snapshotJSON: snapshot))
        var newSnapshot = snapshot
        newSnapshot["owner"] = newOwner
        XCTAssertTrue(try store.publish(scope: newScope, snapshotJSON: newSnapshot))
        XCTAssertEqual(reader.readState().owner, newOwner)

        // 空账号清空组件副本。
        _ = try store.begin(owner: nil)
        XCTAssertNil(reader.readState().owner)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
    }

    func test内嵌周次选择支持翻页边界跨周归零与同账号保留() throws {
        let directory = try fixtureDirectory()
        let store = ScheduleWidgetStore(directory: directory)
        let today = try LocalDate.parse("2026-11-16")
        let scope = try store.begin(owner: "合成甲")
        XCTAssertTrue(try store.publish(scope: scope, snapshotJSON: threeWeekSnapshot(owner: "合成甲")))

        func currentWeek(on date: LocalDate = today) throws -> SelectedWeek {
            let state = store.readState()
            let snapshot = try XCTUnwrap(state.snapshot)
            let base = try XCTUnwrap(ScheduleWidgetParser.selectWeek(semesters: snapshot.semesters, today: date))
            return ScheduleWidgetStore.selectedWeek(from: base, choice: state.weekChoice, today: date)
        }

        XCTAssertEqual(try currentWeek().week.serialNumber, 2)
        store.bumpWeek(delta: 1, today: today)
        XCTAssertEqual(try currentWeek().week.serialNumber, 3)
        // 末周继续向后仍停在边界。
        store.bumpWeek(delta: 1, today: today)
        XCTAssertEqual(try currentWeek().week.serialNumber, 3)
        // 零步长回到本周。
        store.bumpWeek(delta: 0, today: today)
        XCTAssertEqual(try currentWeek().week.serialNumber, 2)
        // 首周重复翻页停在边界。
        store.bumpWeek(delta: -1, today: today)
        store.bumpWeek(delta: -1, today: today)
        let first = try currentWeek()
        XCTAssertEqual(first.week.serialNumber, 1)
        XCTAssertFalse(first.canGoBack)
        XCTAssertTrue(first.canGoForward)

        // 跨周边界自动回到新本周（第3周）。
        let nextWeekDay = try LocalDate.parse("2026-11-23")
        XCTAssertEqual(try currentWeek(on: nextWeekDay).week.serialNumber, 3)

        // 同账号刷新保留内嵌周次选择。
        let refreshedScope = try store.begin(owner: "合成甲")
        XCTAssertTrue(try store.publish(scope: refreshedScope, snapshotJSON: threeWeekSnapshot(owner: "合成甲")))
        XCTAssertEqual(try currentWeek().week.serialNumber, 1)

        // 换账号和退出归零。
        let otherScope = try store.begin(owner: "合成乙")
        XCTAssertTrue(try store.publish(scope: otherScope, snapshotJSON: threeWeekSnapshot(owner: "合成乙")))
        XCTAssertEqual(try currentWeek().week.serialNumber, 2)
        store.bumpWeek(delta: 1, today: today)
        XCTAssertEqual(try currentWeek().week.serialNumber, 3)
        _ = try store.begin(owner: nil)
        XCTAssertNil(store.readState().weekChoice)
    }
}

private extension Array {
    var single: Element? { count == 1 ? self[0] : nil }
}

final class NotificationGrantStoreTests: XCTestCase {
    private func fixtureDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    func testSealAndOpenRejectsAadTamperAndCorruptEnvelope() throws {
        let key = SymmetricKey(size: .bits256)
        let plaintext = Data("{\"generation\":7}".utf8)
        let sealed = try NotificationGrantStore.seal(key: key, accountId: "acc-a", plaintext: plaintext)
        XCTAssertEqual(sealed.first, 1)
        XCTAssertEqual(sealed.count, 1 + 12 + plaintext.count + 16)
        XCTAssertEqual(try NotificationGrantStore.open(key: key, accountId: "acc-a", data: sealed), plaintext)
        let padded = Data([0xAA, 0xBB]) + sealed + Data([0xCC])
        let slice = padded[2..<(2 + sealed.count)]
        XCTAssertEqual(try NotificationGrantStore.open(key: key, accountId: "acc-a", data: slice), plaintext)

        // AAD 绑定账号 ID：同密钥换账号解密必须失败。
        XCTAssertThrowsError(try NotificationGrantStore.open(key: key, accountId: "acc-b", data: sealed))

        // 标签篡改与版本篡改均拒绝。
        var tamperedTag = sealed
        tamperedTag[tamperedTag.count - 1] ^= 1
        XCTAssertThrowsError(try NotificationGrantStore.open(key: key, accountId: "acc-a", data: tamperedTag))

        var badVersion = sealed
        badVersion[0] = 2
        XCTAssertThrowsError(try NotificationGrantStore.open(key: key, accountId: "acc-a", data: badVersion))

        XCTAssertThrowsError(try NotificationGrantStore.open(key: key, accountId: "acc-a", data: Data(repeating: 1, count: 28)))
    }

    func testKeychainWriteReadTamperAndDeleteRevokesKeyAndFile() throws {
        let directory = try fixtureDirectory()
        let accountId = "synthetic-\(UUID().uuidString.lowercased())"
        let otherAccount = "synthetic-\(UUID().uuidString.lowercased())"
        let fileURL = directory.appendingPathComponent("accounts/\(accountId)/notification-grant.enc")
        let otherURL = directory.appendingPathComponent("accounts/\(otherAccount)/notification-grant.enc")
        let store = NotificationGrantStore()
        addTeardownBlock {
            try? store.delete(accountId: accountId, fileURL: fileURL)
            try? store.delete(accountId: otherAccount, fileURL: otherURL)
        }

        XCTAssertNil(try store.read(accountId: accountId, fileURL: fileURL))
        // 文件与密钥均缺失时 delete 幂等。
        XCTAssertNoThrow(try store.delete(accountId: accountId, fileURL: fileURL))

        let payload = Data("{\"dbKey\":\"synthetic-secret\",\"generation\":1}".utf8)
        try store.write(accountId: accountId, fileURL: fileURL, plaintext: payload)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
        let raw = try Data(contentsOf: fileURL)
        XCTAssertEqual(raw.first, 1)
        XCTAssertFalse(raw.range(of: Data("synthetic-secret".utf8)) != nil)
        let values = try fileURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
        XCTAssertEqual(try store.read(accountId: accountId, fileURL: fileURL), payload)

        // 其他账号有独立 Keychain 密钥时读取该密文必须失败。
        try store.write(accountId: otherAccount, fileURL: otherURL, plaintext: Data("other".utf8))
        XCTAssertThrowsError(try store.read(accountId: otherAccount, fileURL: fileURL))

        // 密文篡改抛出错误。
        var corrupted = raw
        corrupted[corrupted.count - 1] ^= 1
        try corrupted.write(to: fileURL)
        XCTAssertThrowsError(try store.read(accountId: accountId, fileURL: fileURL))

        // delete 同时删除文件与 Keychain 密钥；重放旧密文也因密钥已吊销而返回 nil。
        try store.delete(accountId: accountId, fileURL: fileURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertNil(try store.read(accountId: accountId, fileURL: fileURL))
        try raw.write(to: fileURL)
        XCTAssertNil(try store.read(accountId: accountId, fileURL: fileURL))
        try store.delete(accountId: accountId, fileURL: fileURL)
    }
}

final class ScheduleDisplayTests: XCTestCase {
    func test从周次教师串提取教师名() {
        XCTAssertEqual(ScheduleDisplay.teacher(from: "1周,4-6周[理论]/合成教师[主讲]"), "合成教师")
        XCTAssertEqual(ScheduleDisplay.teacher(from: "1-16周/合成甲[主讲],合成乙[辅讲]"), "合成甲、合成乙")
        XCTAssertEqual(ScheduleDisplay.teacher(from: "1-16周/合成甲，合成乙"), "合成甲、合成乙")
        XCTAssertEqual(ScheduleDisplay.teacher(from: "合成甲[主讲]"), "合成甲")
        XCTAssertNil(ScheduleDisplay.teacher(from: "1-16周/[主讲]"))
        XCTAssertEqual(ScheduleDisplay.teacher(from: "1-16周/合成甲"), "合成甲")
        XCTAssertEqual(ScheduleDisplay.teacher(from: " 1-16周 / 合成甲 \n"), "合成甲")
        XCTAssertEqual(ScheduleDisplay.teacher(from: "合成甲"), "合成甲")
        XCTAssertNil(ScheduleDisplay.teacher(from: "1-16周 合成甲"))
        XCTAssertNil(ScheduleDisplay.teacher(from: "1-3周/甲/乙"))
        XCTAssertNil(ScheduleDisplay.teacher(from: "1-3周/ "))
        XCTAssertNil(ScheduleDisplay.teacher(from: nil))
        XCTAssertNil(ScheduleDisplay.teacher(from: " \n\t "))
        XCTAssertNil(ScheduleDisplay.teacher(from: "1-16周"))
    }
}

final class ScheduleTimelineTests: XCTestCase {
    private func time(_ value: String) throws -> Date {
        try XCTUnwrap(ISO8601DateFormatter().date(from: value))
    }

    private func item(_ name: String, start: String, end: String?) throws -> SavedAgendaItem {
        SavedAgendaItem(
            date: try LocalDate.parse("2026-11-23"),
            course: WidgetCourse(courseName: name, dayOfWeek: 1, beginSection: 1, endSection: 2,
                                 beginTime: start, endTime: end, placeName: nil, weeksAndTeachers: nil))
    }

    func test七点五十五生成开课下课和上海午夜() throws {
        let agenda = [try item("合成甲", start: "08:00", end: "09:35")]
        let now = try time("2026-11-23T07:55:00+08:00")
        let start = try time("2026-11-23T08:00:00+08:00")
        let end = try time("2026-11-23T09:35:00+08:00")
        let midnight = try time("2026-11-24T00:00:00+08:00")
        let dates = ScheduleTimeline.dates(now: now, agenda: agenda)
        XCTAssertEqual(dates, [now, start, end, midnight])
        XCTAssertEqual(LocalDate.today(now: try XCTUnwrap(dates.last)).formatted(), "2026-11-24")
        XCTAssertFalse(ScheduleTimeline.nextCourse(agenda: agenda, now: "07:55").1)
        XCTAssertTrue(ScheduleTimeline.nextCourse(agenda: agenda, now: "08:00").1)
        XCTAssertNil(ScheduleTimeline.nextCourse(agenda: agenda, now: "09:35").0)
    }

    func test缺结束时间最多进行到下一节或午夜() throws {
        let first = try item("合成甲", start: "08:00", end: nil)
        let second = try item("合成乙", start: "10:00", end: nil)
        let agenda = [first, second]
        XCTAssertEqual(ScheduleTimeline.nextCourse(agenda: agenda, now: "09:59").0?.course.courseName, "合成甲")
        XCTAssertEqual(ScheduleTimeline.nextCourse(agenda: agenda, now: "10:00").0?.course.courseName, "合成乙")
        XCTAssertTrue(ScheduleTimeline.nextCourse(agenda: agenda, now: "23:59").1)
        XCTAssertTrue(ScheduleTimeline.hasEnded(first, today: first.date, clock: "10:00", agenda: agenda))
        XCTAssertTrue(ScheduleTimeline.hasEnded(second, today: second.date.adding(days: 1), clock: "00:00", agenda: []))
    }
}

final class ScheduleWeekLaneTests: XCTestCase {
    func test链式重叠共用道宽且无关课程占满列() {
        let sections: [(Int, Int)] = [(1, 2), (2, 3), (3, 4), (6, 7)]
        let courses = sections.map { begin, end in
            WidgetCourse(courseName: "合成\(begin)", dayOfWeek: 1, beginSection: begin, endSection: end)
        }
        let placed = ScheduleWeekLanes.layout(courses)
        XCTAssertEqual(placed.map(\.count), [2, 2, 2, 1])
        XCTAssertEqual(placed.map(\.lane), [0, 1, 0, 0])
        for (leftIndex, left) in placed.enumerated() {
            for right in placed.dropFirst(leftIndex + 1) {
                guard left.course.endSection! >= right.course.beginSection! else { continue }
                let leftMin = Double(left.lane) / Double(left.count)
                let leftMax = Double(left.lane + 1) / Double(left.count)
                let rightMin = Double(right.lane) / Double(right.count)
                let rightMax = Double(right.lane + 1) / Double(right.count)
                XCTAssertTrue(leftMax <= rightMin || rightMax <= leftMin)
            }
        }
    }
}

final class NotificationPresenterTests: XCTestCase {
    private func item(_ index: Int) -> [String: Any] {
        ["id": "test-\(index)", "channel": "agenda_ddl", "fireAtMs": 1000000 + index * 60000,
         "title": "合成标题", "body": "合成内容", "redactedTitle": "提醒", "redactedBody": "请打开应用",
         "deepLink": "ubaa://open?target=mail&index=\(index)"]
    }

    func testNearest64FutureRequestsHaveStableIdentifiers() throws {
        let payload: [String: Any] = [
            "items": (-1...68).reversed().map(item),
            "hideDetailsOnLockScreen": true,
        ]
        let requests = try NotificationPresenter.localRequests(payload, now: Date(timeIntervalSince1970: 1000))
        XCTAssertEqual(requests.map(\.identifier), (1...64).map { "ubaa.local.test-\($0)" })
        let first = try XCTUnwrap(requests.first)
        XCTAssertEqual(first.content.threadIdentifier, "agenda_ddl")
        XCTAssertEqual(first.content.title, "提醒")
        XCTAssertEqual(first.content.body, "请打开应用")
        XCTAssertNotNil(first.trigger)
    }

    func testImmediateTapReachesLaunchInboxAndCompletes() throws {
        XCTAssertEqual(AppLaunchInbox.channelName, "cn.edu.buaa.ubaa/app-launch")
        let inbox = AppLaunchInbox()
        let presenter = NotificationPresenter(inbox: inbox)
        var args = item(1)
        args["hideDetailsOnLockScreen"] = false
        let request = try NotificationPresenter.immediateRequest(args)
        XCTAssertEqual(request.identifier, "ubaa.push.test-1")
        XCTAssertNil(request.trigger)
        XCTAssertEqual(request.content.title, "合成标题")
        let done = expectation(description: "点击通知后完成回调")
        presenter.didReceive(request) {
            XCTAssertEqual(inbox.take(), args["deepLink"] as? String)
            done.fulfill()
        }
        wait(for: [done], timeout: 1)
    }

    func testWillPresentSuppressesForegroundNotification() {
        var options: UNNotificationPresentationOptions?
        NotificationPresenter.shared.willPresent { options = $0 }
        XCTAssertEqual(options, [])
    }

    func testCapabilitiesReportAgentReminderSupported() {
        let granted = NotificationPresenter.capabilities(for: .authorized)
        XCTAssertEqual(granted["supported"] as? Bool, true)
        XCTAssertEqual(granted["canScheduleLocal"] as? Bool, true)
        XCTAssertEqual(granted["supportsAgentReminder"] as? Bool, true)
        XCTAssertEqual(granted["supportsBackgroundPoll"] as? Bool, true)
        XCTAssertEqual(granted["permissionStatus"] as? String, "granted")
        XCTAssertEqual(NotificationPresenter.capabilities(for: .notDetermined)["permissionStatus"] as? String, "notDetermined")
        XCTAssertEqual(NotificationPresenter.capabilities(for: .denied)["permissionStatus"] as? String, "denied")
        XCTAssertEqual(NotificationPresenter.capabilities(for: .denied)["supportsAgentReminder"] as? Bool, true)
    }

    func testSubSecondFutureLocalRequestClampsTriggerToOneSecond() throws {
        var soon = item(1)
        soon["fireAtMs"] = 1_000_050
        let requests = try NotificationPresenter.localRequests(
            ["items": [soon], "hideDetailsOnLockScreen": false],
            now: Date(timeIntervalSince1970: 1000)
        )
        let trigger = try XCTUnwrap(requests.first?.trigger as? UNTimeIntervalNotificationTrigger)
        XCTAssertEqual(trigger.timeInterval, 1.0)
    }
}

final class BackgroundPollManagerTests: XCTestCase {
    private func fixtureDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    func testPointerPersistenceExcludesBackupAndMatchesAccount() throws {
        let dir = try fixtureDirectory()
        let pointerURL = dir.appendingPathComponent("UBAA/background-poll-active.json")
        let manager = BackgroundPollManager(pointerURLProvider: { pointerURL })

        XCTAssertNil(manager.readPointer())
        let pointer = ActivePollPointer(
            accountId: "0123456789abcdef0123456789abcdef",
            configDir: dir.path,
            intervalSeconds: 1800
        )
        try manager.writePointer(pointer)
        XCTAssertEqual(manager.readPointer(), pointer)
        let values = try pointerURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)

        // 其他账号不清理当前活跃指针。
        XCTAssertFalse(try manager.clearPointerIfMatches(accountId: "fedcba9876543210fedcba9876543210"))
        XCTAssertEqual(manager.readPointer(), pointer)

        // 同账号清理成功。
        XCTAssertTrue(try manager.clearPointerIfMatches(accountId: pointer.accountId))
        XCTAssertNil(manager.readPointer())

        // 损坏文件自愈为空。
        try FileManager.default.createDirectory(
            at: pointerURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("{corrupt".utf8).write(to: pointerURL)
        XCTAssertNil(manager.readPointer())
        XCTAssertFalse(FileManager.default.fileExists(atPath: pointerURL.path))
    }

    func testPollCycleOnlyAcksPresentedDeliveriesAndRevokeCleansState() async throws {
        let dir = try fixtureDirectory()
        let pointerURL = dir.appendingPathComponent("UBAA/background-poll-active.json")
        let accountId = "synthetic-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16))"
        let grantStore = NotificationGrantStore()
        var scheduledIntervals: [TimeInterval] = []
        var cancelCalls = 0
        var pollDigest: String?
        var ackDigest: String?
        var ackedJson: String?
        var revokedAccounts: [(String, String)] = []

        let manager = BackgroundPollManager(
            grantStore: grantStore,
            pointerURLProvider: { pointerURL },
            runPoll: { _, _, expectedDigest, _, budgetMs, allowOcr in
                pollDigest = expectedDigest
                XCTAssertEqual(budgetMs, BackgroundPollManager.pollBudgetMs)
                XCTAssertFalse(allowOcr)
                return """
                {"status":"ok","deliveries":[
                  {"id":"m1","channel":"mail","title":"t1","body":"b1","redactedTitle":"rt1","redactedBody":"rb1","hideDetailsOnLockScreen":false,"deepLink":"ubaa://open?target=utility&utility=mail"},
                  {"id":"m2","channel":"campus_updates","title":"t2","body":"b2","redactedTitle":"rt2","redactedBody":"rb2","hideDetailsOnLockScreen":true,"deepLink":"ubaa://open?target=utility&utility=dormitory"}
                ]}
                """
            },
            ackDeliveries: { _, _, expectedDigest, idsJson in
                ackDigest = expectedDigest
                ackedJson = idsJson
                return true
            },
            revokeAccount: { configDir, id in
                revokedAccounts.append((configDir, id))
                return true
            },
            scheduleTask: { interval in
                scheduledIntervals.append(interval)
                return true
            },
            cancelTask: { cancelCalls += 1 },
            canPresent: { true },
            presentDelivery: { item in
                if (item["id"] as? String) == "m2" {
                    throw NSError(domain: "test", code: 1)
                }
            }
        )
        addTeardownBlock {
            try? manager.revokeBackgroundGrant(accountId: accountId, configDir: dir.path)
        }

        let scheduled = try manager.syncBackgroundGrant(
            accountId: accountId,
            configDir: dir.path,
            grantJson: "{\"version\":1}",
            enabled: true,
            intervalMinutes: 10
        )
        XCTAssertTrue(scheduled)
        XCTAssertEqual(scheduledIntervals, [BackgroundPollManager.minimumIntervalSeconds])

        let grantURL = try BackgroundPollManager.grantFileURL(configDir: dir.path, accountId: accountId)
        let expectedSha = try XCTUnwrap(try grantStore.readSealedSha256Hex(fileURL: grantURL))
        XCTAssertEqual(expectedSha.count, 64)

        let outcome = await manager.runPollCycle(nowMs: 1_800_000_000_000)
        XCTAssertEqual(outcome.status, "ok")
        XCTAssertEqual(pollDigest, expectedSha)
        XCTAssertEqual(ackDigest, expectedSha)
        XCTAssertEqual(outcome.presentedIds, ["m1"])
        XCTAssertTrue(outcome.acked)
        XCTAssertEqual(ackedJson, "[\"m1\"]")

        try manager.revokeBackgroundGrant(accountId: accountId, configDir: dir.path)
        XCTAssertEqual(cancelCalls, 1)
        XCTAssertNil(manager.readPointer())
        XCTAssertEqual(revokedAccounts.count, 1)
        XCTAssertEqual(revokedAccounts.first?.1, accountId)
    }

    func testPostCommitRevokeSkipsPresentationAndSchedulingFailurePropagates() async throws {
        let dir = try fixtureDirectory()
        let pointerURL = dir.appendingPathComponent("UBAA/background-poll-active.json")
        let accountId = "synthetic-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16))"
        let grantStore = NotificationGrantStore()
        var presentCalls = 0
        var ackCalls = 0
        var managerRef: BackgroundPollManager?

        let manager = BackgroundPollManager(
            grantStore: grantStore,
            pointerURLProvider: { pointerURL },
            runPoll: { _, _, _, _, _, _ in
                // 模拟 Rust commit 返回投递项之后、系统展示之前发生退登撤销！
                try? managerRef?.revokeBackgroundGrant(accountId: accountId, configDir: dir.path)
                return """
                {"status":"ok","deliveries":[
                  {"id":"stale-1","channel":"mail","title":"t1","body":"b1","redactedTitle":"rt1","redactedBody":"rb1","hideDetailsOnLockScreen":false,"deepLink":"ubaa://open?target=utility&utility=mail"}
                ]}
                """
            },
            ackDeliveries: { _, _, _, _ in
                ackCalls += 1
                return true
            },
            revokeAccount: { _, _ in true },
            scheduleTask: { _ in false }, // 模拟 BGTaskScheduler 不可用（例如 Simulator / 关闭后台刷新）。
            cancelTask: {},
            canPresent: { true },
            presentDelivery: { _ in presentCalls += 1 }
        )
        managerRef = manager
        addTeardownBlock {
            try? manager.revokeBackgroundGrant(accountId: accountId, configDir: dir.path)
        }

        let scheduled = try manager.syncBackgroundGrant(
            accountId: accountId,
            configDir: dir.path,
            grantJson: "{\"version\":1}",
            enabled: true,
            intervalMinutes: 30
        )
        XCTAssertFalse(scheduled)

        let outcome = await manager.runPollCycle(nowMs: 1_800_000_000_000)
        XCTAssertTrue(outcome.presentedIds.isEmpty)
        XCTAssertFalse(outcome.acked)
        XCTAssertEqual(presentCalls, 0)
        XCTAssertEqual(ackCalls, 0)
    }

    func testRealCffiPollAckAndRevokeRoundTrip() async throws {
        let dir = try fixtureDirectory()
        let pointerURL = dir.appendingPathComponent("UBAA/background-poll-active.json")
        let accountId = "0123456789abcdef0123456789abcdef"
        let accountDir = dir.appendingPathComponent("accounts/\(accountId)", isDirectory: true)
        try FileManager.default.createDirectory(at: accountDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: dir.appendingPathComponent("accounts").path
        )
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: accountDir.path)

        var presented: [[String: Any]] = []
        let manager = BackgroundPollManager(
            grantStore: NotificationGrantStore(),
            pointerURLProvider: { pointerURL },
            scheduleTask: { _ in true },
            cancelTask: {},
            canPresent: { true },
            presentDelivery: { item in presented.append(item) }
        )
        addTeardownBlock {
            try? manager.revokeBackgroundGrant(accountId: accountId, configDir: dir.path)
        }

        let grantJson = """
        {
          "version": 1,
          "account_id": "\(accountId)",
          "grant_generation": 9,
          "notifications_db_key": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
          "hide_details_on_lock_screen": false,
          "dnd_enabled": false,
          "dnd_start_minutes": 1380,
          "dnd_end_minutes": 450,
          "mail": null,
          "dormitory": {
            "enabled": true,
            "bound_at_epoch_ms": 1,
            "low_threshold_kwh": 20.0,
            "bindings": [
              {
                "source": "shsd",
                "id": 6,
                "kind": "air_conditioning",
                "address": "synthetic-room-ac"
              },
              {
                "source": "shsd",
                "id": 7,
                "kind": "lighting",
                "address": "synthetic-room-light"
              }
            ]
          },
          "sso": null
        }
        """

        let scheduled = try manager.syncBackgroundGrant(
            accountId: accountId,
            configDir: dir.path,
            grantJson: grantJson,
            enabled: true,
            intervalMinutes: 30
        )
        XCTAssertTrue(scheduled)

        // 首次轮询命中过期绑定，产生 1 条确定性提醒并由真实 C-FFI ack 确认。
        let first = await manager.runPollCycle(nowMs: 1_800_000_000_000)
        XCTAssertEqual(first.status, "ok")
        XCTAssertEqual(first.presentedIds.count, 1)
        XCTAssertTrue(first.acked)
        XCTAssertEqual(presented.count, 1)
        XCTAssertEqual(presented.first?["channel"] as? String, "campus_updates")
        XCTAssertEqual(
            presented.first?["deepLink"] as? String,
            "ubaa://open?target=utility&utility=dormitory&owner=\(accountId)&generation=9&forceRefresh=true"
        )

        // 再次轮询已确认的提醒不重复投递。
        let second = await manager.runPollCycle(nowMs: 1_800_000_060_000)
        XCTAssertEqual(second.status, "ok")
        XCTAssertTrue(second.presentedIds.isEmpty)

        // 撤销清理通知库、授权密文与指针。
        try manager.revokeBackgroundGrant(accountId: accountId, configDir: dir.path)
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: accountDir.appendingPathComponent("notifications.sqlite").path
            )
        )
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: accountDir.appendingPathComponent("notification-grant.enc").path
            )
        )
    }
}
