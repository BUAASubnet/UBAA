import Darwin
import Foundation

/// 与 Android `WidgetStore.kt` 同合同的组件存储。
/// 在 App Group 容器中以原子明文 JSON（`schedule-widgets.json`）保存课表投影与内嵌 `choices`
/// （含周次翻页锚点与偏移），开启 `AfterFirstUnlock` 文件保护并排除 iCloud 备份。
final class ScheduleWidgetStore {
    static let appGroupID = "group.cn.edu.ubaa"
    static let shared = ScheduleWidgetStore(directory:
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID))

    private let limit = 4 * 1024 * 1024
    private let queue = DispatchQueue(label: "cn.edu.ubaa.schedule-widget-store")
    private let directory: URL?
    private let removeItem: (URL) throws -> Void
    private var publication: (owner: String, scope: String)?

    init(directory: URL?, removeItem: @escaping (URL) throws -> Void = FileManager.default.removeItem(at:)) {
        self.directory = directory
        self.removeItem = removeItem
    }

    enum StoreError: Error {
        case unavailable
        case corrupt
    }

    struct WeekChoice: Equatable {
        let anchor: String
        let offset: Int
    }

    enum ReadState {
        case missing
        case unavailable
        case corrupt
        case available(WidgetSnapshot, weekChoice: WeekChoice? = nil)

        var snapshot: WidgetSnapshot? {
            if case let .available(snapshot, _) = self { return snapshot }
            return nil
        }

        var owner: String? { snapshot?.owner }

        var weekChoice: WeekChoice? {
            if case let .available(_, choice) = self { return choice }
            return nil
        }
    }

    // MARK: - 容器路径、跨进程锁与遗留清理

    private static let lockFileName = ".schedule-widgets.lock"

    private var fileURL: URL? {
        directory?.appendingPathComponent("schedule-widgets.json")
    }

    private var lockURL: URL? {
        directory?.appendingPathComponent(Self.lockFileName)
    }

    private func withFileLock<T>(_ body: () throws -> T) throws -> T {
        guard let directory, let lockURL else { throw StoreError.unavailable }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var fd: Int32 = -1
        while true {
            fd = Darwin.open(lockURL.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_EXLOCK, 0o600)
            if fd >= 0 { break }
            if errno != EINTR {
                throw StoreError.unavailable
            }
        }
        defer { _ = Darwin.close(fd) }
        var target = lockURL
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? target.setResourceValues(values)
        return try body()
    }

    private static let legacyFiles = [
        "schedule-widgets.enc",
        "schedule-widgets.key",
        "week-offset.json",
    ]

    private func cleanupLegacyLocked() {
        guard let directory else { return }
        for name in Self.legacyFiles {
            let url = directory.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) {
                try? removeItem(url)
            }
        }
    }

    private func revokeLocked() throws {
        guard let fileURL else { throw StoreError.unavailable }
        cleanupLegacyLocked()
        do {
            try removeItem(fileURL)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            // 文件已不存在。
        }
    }

    // MARK: - 原子 JSON 读写

    private func readFile(at url: URL) throws -> Data? {
        do {
            return try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        } catch {
            throw StoreError.unavailable
        }
    }

    private func readLocked() throws -> [String: Any]? {
        guard let fileURL else { throw StoreError.unavailable }
        guard let data = try readFile(at: fileURL) else { return nil }
        guard data.count <= limit else { throw StoreError.corrupt }
        guard
            let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw StoreError.corrupt }
        return object
    }

    private func writeLocked(_ value: [String: Any]) throws {
        guard let fileURL else { throw StoreError.unavailable }
        cleanupLegacyLocked()
        let plain = try JSONSerialization.data(withJSONObject: value)
        guard plain.count <= limit else { throw StoreError.corrupt }
        try plain.write(
            to: fileURL,
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
        var target = fileURL
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? target.setResourceValues(values)
    }

    private static func parseWeekChoice(from state: [String: Any]) -> WeekChoice? {
        guard let choices = state["choices"] as? [String: Any],
              let week = choices["week"] as? [String: Any],
              let anchor = week["anchor"] as? String,
              let offset = week["offset"] as? Int
        else { return nil }
        return WeekChoice(anchor: anchor, offset: offset)
    }

    // MARK: - 发布协议

    /// 代次只在发布进程内有效。换账号或退出时先清理旧文件；同账号刷新保留既有选择。
    func begin(owner: String?) throws -> String {
        try queue.sync {
            try withFileLock {
                if let owner, owner.isEmpty || owner.count > 128 { throw StoreError.corrupt }
                let previousOwner = publication?.owner ?? ((try? readLocked())?["owner"] as? String)
                publication = nil
                if owner == nil || previousOwner != owner { try revokeLocked() }
                let scope = UUID().uuidString.lowercased()
                if let owner { publication = (owner, scope) }
                return scope
            }
        }
    }

    /// 校验发布代次与账号后替换课表投影；代次失效返回 `false`。
    @discardableResult
    func publish(scope: String, snapshotJSON: [String: Any]) throws -> Bool {
        try queue.sync {
            try withFileLock {
                let parsed = try ScheduleWidgetParser.parseSnapshot(snapshotJSON)
                guard let publication, publication.scope == scope, publication.owner == parsed.owner
                else { return false }
                var payload: [String: Any] = ["owner": parsed.owner, "snapshot": snapshotJSON]
                if let existing = try? readLocked(),
                   existing["owner"] as? String == parsed.owner,
                   let choices = existing["choices"] as? [String: Any] {
                    payload["choices"] = choices
                }
                try writeLocked(payload)
                return true
            }
        }
    }

    func readState() -> ReadState {
        queue.sync {
            do {
                guard let state = try readLocked() else { return .missing }
                guard let raw = state["snapshot"] as? [String: Any],
                      let snapshot = try? ScheduleWidgetParser.parseSnapshot(raw),
                      state["owner"] as? String == snapshot.owner
                else { return .corrupt }
                return .available(snapshot, weekChoice: Self.parseWeekChoice(from: state))
            } catch StoreError.unavailable {
                return .unavailable
            } catch {
                return .corrupt
            }
        }
    }

    // MARK: - 内嵌周次选择

    /// 翻页偏移；`delta == 0` 表示回到本周（对齐 Android 的 step=0 语义）。
    func bumpWeek(delta: Int, today: LocalDate) {
        guard (-1...1).contains(delta) else { return }
        queue.sync {
            try? withFileLock {
                guard var state = try? readLocked(),
                      let raw = state["snapshot"] as? [String: Any],
                      let snapshot = try? ScheduleWidgetParser.parseSnapshot(raw),
                      state["owner"] as? String == snapshot.owner,
                      let base = ScheduleWidgetParser.selectWeek(semesters: snapshot.semesters, today: today),
                      let baseIndex = base.index
                else { return }
                let weeks = base.semester.weeks
                let choice = Self.parseWeekChoice(from: state)
                let monday = today.adding(days: -(today.isoWeekday - 1)).formatted()
                let currentOffset = choice?.anchor == monday ? (choice?.offset ?? 0) : 0
                let index = baseIndex + max(-baseIndex, min(weeks.count - 1 - baseIndex, currentOffset))
                let next = delta == 0 ? baseIndex : index + delta
                guard weeks.indices.contains(next) else { return }
                var choices = (state["choices"] as? [String: Any]) ?? [:]
                choices["week"] = [
                    "anchor": monday,
                    "offset": next - baseIndex,
                ]
                state["choices"] = choices
                try? writeLocked(state)
            }
        }
    }

    static func selectedWeek(from base: SelectedWeek, choice: WeekChoice?, today: LocalDate) -> SelectedWeek {
        guard let baseIndex = base.index else { return base }
        let monday = today.adding(days: -(today.isoWeekday - 1)).formatted()
        let currentOffset = choice?.anchor == monday ? (choice?.offset ?? 0) : 0
        let weeks = base.semester.weeks
        let index = baseIndex + max(-baseIndex, min(weeks.count - 1 - baseIndex, currentOffset))
        return SelectedWeek(semester: base.semester, week: weeks[index])
    }
}
