import BackgroundTasks
import Foundation
import UserNotifications

/// 仅保存当前启用后台轮询的账号 ID 与配置根目录等非密元数据；
/// 任何凭据与密钥只以 Keychain + AES-GCM 密封保存在 `<configDir>/accounts/<id>/notification-grant.enc`。
struct ActivePollPointer: Codable, Equatable {
  let accountId: String
  let configDir: String
  let intervalSeconds: Double?
}

/// iOS `BGAppRefreshTask` 与 Rust C-FFI（`ubaa_bg_*`）后台通知轮询管理器。
/// 仅编译进 `Runner` / `RunnerTests`，绝不进入 `ScheduleWidget`。
final class BackgroundPollManager {
  static let shared = BackgroundPollManager()

  static let taskIdentifier = "cn.edu.ubaa.refresh"
  static let defaultIntervalSeconds: TimeInterval = 30 * 60
  static let minimumIntervalSeconds: TimeInterval = 15 * 60
  static let pollBudgetMs: UInt64 = 22_000

  struct PollOutcome: Equatable {
    let status: String
    let presentedIds: [String]
    let acked: Bool
    let succeeded: Bool
  }

  enum ManagerError: Error {
    case invalidArguments
    case storageUnavailable
    case revokeFailed
  }

  typealias RunPollFn = (String, Data, String?, Int64, UInt64, Bool) -> String?
  typealias AckDeliveriesFn = (String, Data, String?, String) -> Bool
  typealias RevokeAccountFn = (String, String) -> Bool
  typealias ScheduleTaskFn = (TimeInterval) -> Bool
  typealias CancelTaskFn = () -> Void
  typealias CanPresentFn = () async -> Bool
  typealias PresentDeliveryFn = ([String: Any]) async throws -> Void

  private let grantStore: NotificationGrantStore
  private let pointerURLProvider: () -> URL?
  private let runPoll: RunPollFn
  private let ackDeliveries: AckDeliveriesFn
  private let revokeAccount: RevokeAccountFn
  private let scheduleTask: ScheduleTaskFn
  private let cancelTask: CancelTaskFn
  private let canPresent: CanPresentFn
  private let presentDelivery: PresentDeliveryFn

  private let stateLock = NSLock()
  private var registered = false
  private var revocationEpoch: UInt64 = 0
  private var activePollTasks: [UUID: Task<Void, Never>] = [:]

  init(
    grantStore: NotificationGrantStore = .shared,
    pointerURLProvider: @escaping () -> URL? = BackgroundPollManager.defaultPointerURL,
    runPoll: @escaping RunPollFn = BackgroundPollManager.defaultRunPoll,
    ackDeliveries: @escaping AckDeliveriesFn = BackgroundPollManager.defaultAckDeliveries,
    revokeAccount: @escaping RevokeAccountFn = BackgroundPollManager.defaultRevokeAccount,
    scheduleTask: @escaping ScheduleTaskFn = BackgroundPollManager.defaultScheduleTask,
    cancelTask: @escaping CancelTaskFn = BackgroundPollManager.defaultCancelTask,
    canPresent: @escaping CanPresentFn = BackgroundPollManager.defaultCanPresent,
    presentDelivery: @escaping PresentDeliveryFn = { try await NotificationPresenter.shared.showImmediate($0) }
  ) {
    self.grantStore = grantStore
    self.pointerURLProvider = pointerURLProvider
    self.runPoll = runPoll
    self.ackDeliveries = ackDeliveries
    self.revokeAccount = revokeAccount
    self.scheduleTask = scheduleTask
    self.cancelTask = cancelTask
    self.canPresent = canPresent
    self.presentDelivery = presentDelivery
  }

  // MARK: - Registration & Scheduling

  /// 必须在 `AppDelegate.application(_:didFinishLaunchingWithOptions:)` 返回前同步调用。
  func register() {
    stateLock.lock()
    if registered {
      stateLock.unlock()
      return
    }
    registered = true
    stateLock.unlock()

    BGTaskScheduler.shared.register(
      forTaskWithIdentifier: Self.taskIdentifier,
      using: nil
    ) { [weak self] task in
      guard let refreshTask = task as? BGAppRefreshTask else {
        task.setTaskCompleted(success: false)
        return
      }
      self?.handleRefreshTask(refreshTask)
    }
  }

  @discardableResult
  func scheduleNext(intervalSeconds: TimeInterval = defaultIntervalSeconds) -> Bool {
    scheduleTask(max(Self.minimumIntervalSeconds, intervalSeconds))
  }

  // MARK: - Foreground Grant Sync & Revocation

  @discardableResult
  func syncBackgroundGrant(
    accountId: String,
    configDir: String,
    grantJson: String,
    enabled: Bool,
    intervalMinutes: Int = 30
  ) throws -> Bool {
    if !enabled || grantJson.isEmpty {
      try revokeBackgroundGrant(accountId: accountId, configDir: configDir)
      return true
    }
    let grantFile = try Self.grantFileURL(configDir: configDir, accountId: accountId)
    var plaintext = Data(grantJson.utf8)
    defer { plaintext.resetBytes(in: 0..<plaintext.count) }

    var displacedAccount: ActivePollPointer?
    stateLock.lock()
    revocationEpoch &+= 1
    let inFlight = Array(activePollTasks.values)
    let previous = readPointerUnlocked()
    if let previous, previous.accountId != accountId {
      displacedAccount = previous
    }
    stateLock.unlock()
    for task in inFlight {
      task.cancel()
    }

    if let displaced = displacedAccount {
      revokeAccountArtifactsQuietly(accountId: displaced.accountId, configDir: displaced.configDir)
    }

    let clampedSeconds = max(Self.minimumIntervalSeconds, TimeInterval(intervalMinutes) * 60)
    stateLock.lock()
    do {
      try grantStore.write(accountId: accountId, fileURL: grantFile, plaintext: plaintext)
      try writePointerUnlocked(
        ActivePollPointer(
          accountId: accountId,
          configDir: configDir,
          intervalSeconds: clampedSeconds
        )
      )
      stateLock.unlock()
    } catch {
      stateLock.unlock()
      throw error
    }
    return scheduleNext(intervalSeconds: clampedSeconds)
  }

  func revokeBackgroundGrant(
    accountId: String,
    configDir: String,
    clearForeignActive: Bool = false
  ) throws {
    stateLock.lock()
    revocationEpoch &+= 1
    let inFlight = Array(activePollTasks.values)
    let activePointer = readPointerUnlocked()
    stateLock.unlock()
    for task in inFlight {
      task.cancel()
    }

    let effectiveAccountId: String
    let effectiveConfigDir: String
    if accountId.isEmpty {
      guard let activePointer else {
        cancelTask()
        return
      }
      effectiveAccountId = activePointer.accountId
      effectiveConfigDir = activePointer.configDir
    } else {
      effectiveAccountId = accountId
      effectiveConfigDir = configDir
    }

    let foreignActive =
      clearForeignActive && activePointer != nil && activePointer?.accountId != effectiveAccountId
    let shouldCancel =
      activePointer == nil || activePointer?.accountId == effectiveAccountId || foreignActive

    var firstError: Error?

    if shouldCancel {
      cancelTask()
    }

    if foreignActive, let activePointer {
      do {
        _ = try clearPointerIfMatches(accountId: activePointer.accountId)
      } catch {
        firstError = error
      }
      revokeAccountArtifactsQuietly(
        accountId: activePointer.accountId,
        configDir: activePointer.configDir
      )
    }

    do {
      _ = try clearPointerIfMatches(accountId: effectiveAccountId)
    } catch {
      if firstError == nil { firstError = error }
    }

    do {
      let grantFile = try Self.grantFileURL(configDir: effectiveConfigDir, accountId: effectiveAccountId)
      try grantStore.delete(accountId: effectiveAccountId, fileURL: grantFile)
    } catch {
      if firstError == nil { firstError = error }
    }

    if !effectiveConfigDir.isEmpty && !effectiveAccountId.isEmpty {
      if !revokeAccount(effectiveConfigDir, effectiveAccountId) {
        if firstError == nil { firstError = ManagerError.revokeFailed }
      }
    }

    if let firstError {
      throw firstError
    }
  }

  private func revokeAccountArtifactsQuietly(accountId: String, configDir: String) {
    if let grantFile = try? Self.grantFileURL(configDir: configDir, accountId: accountId) {
      try? grantStore.delete(accountId: accountId, fileURL: grantFile)
    }
    if !configDir.isEmpty && !accountId.isEmpty {
      _ = revokeAccount(configDir, accountId)
    }
  }

  // MARK: - Background Task Execution

  func handleRefreshTask(_ task: BGAppRefreshTask) {
    let pointer = readPointer()
    if let pointer {
      _ = scheduleNext(intervalSeconds: pointer.intervalSeconds ?? Self.defaultIntervalSeconds)
    }

    let completionLock = NSLock()
    var completed = false
    func finish(_ success: Bool) {
      completionLock.lock()
      let shouldComplete = !completed
      completed = true
      completionLock.unlock()
      if shouldComplete {
        task.setTaskCompleted(success: success)
      }
    }

    let taskId = UUID()
    let work = Task.detached(priority: .utility) { [weak self] in
      defer {
        self?.unregisterPollTask(taskId)
      }
      guard let self else {
        finish(false)
        return
      }
      let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
      let outcome = await self.runPollCycle(nowMs: nowMs)
      finish(outcome.succeeded)
    }
    registerPollTask(taskId, task: work)

    task.expirationHandler = { [weak self] in
      work.cancel()
      self?.unregisterPollTask(taskId)
      finish(false)
    }
  }

  private func registerPollTask(_ id: UUID, task: Task<Void, Never>) {
    stateLock.lock()
    activePollTasks[id] = task
    stateLock.unlock()
  }

  private func unregisterPollTask(_ id: UUID) {
    stateLock.lock()
    activePollTasks.removeValue(forKey: id)
    stateLock.unlock()
  }

  private func isPresentationStillAuthorized(
    accountId: String,
    configDir: String,
    grantFile: URL,
    expectedSha256Hex: String,
    startEpoch: UInt64
  ) -> Bool {
    if Task.isCancelled { return false }
    stateLock.lock()
    defer { stateLock.unlock() }
    if revocationEpoch != startEpoch { return false }
    guard let current = readPointerUnlocked(),
          current.accountId == accountId,
          current.configDir == configDir else {
      return false
    }
    guard let currentSha = try? grantStore.readSealedSha256Hex(fileURL: grantFile),
          currentSha == expectedSha256Hex else {
      return false
    }
    return true
  }

  func runPollCycle(
    nowMs: Int64,
    budgetMs: UInt64 = pollBudgetMs,
    allowOcr: Bool = false
  ) async -> PollOutcome {
    stateLock.lock()
    let startEpoch = revocationEpoch
    let pointer = readPointerUnlocked()
    let initialGrant: (URL, Data, String)?
    if let pointer,
       let grantFile = try? Self.grantFileURL(
         configDir: pointer.configDir,
         accountId: pointer.accountId
       ),
       let read = try? grantStore.readWithSha256(
         accountId: pointer.accountId,
         fileURL: grantFile
       ) {
      initialGrant = (grantFile, read.plaintext, read.sealedSha256Hex)
    } else {
      initialGrant = nil
    }
    stateLock.unlock()

    guard let pointer else {
      return PollOutcome(status: "idle", presentedIds: [], acked: false, succeeded: true)
    }
    guard let (grantFile, loadedGrantData, sealedSha256Hex) = initialGrant else {
      return PollOutcome(status: "idle", presentedIds: [], acked: false, succeeded: true)
    }
    var grantData = loadedGrantData
    defer { grantData.resetBytes(in: 0..<grantData.count) }

    guard !Task.isCancelled else {
      return PollOutcome(status: "cancelled", presentedIds: [], acked: false, succeeded: false)
    }

    guard let raw = runPoll(
      pointer.configDir,
      grantData,
      sealedSha256Hex,
      nowMs,
      budgetMs,
      allowOcr
    ),
          let rawData = raw.data(using: .utf8),
          let parsed = try? JSONSerialization.jsonObject(with: rawData) as? [String: Any] else {
      return PollOutcome(status: "error", presentedIds: [], acked: false, succeeded: false)
    }

    let status = parsed["status"] as? String ?? "error"
    let deliveries = parsed["deliveries"] as? [[String: Any]] ?? []
    var presentedIds: [String] = []

    if !deliveries.isEmpty && !Task.isCancelled {
      let allowed = await canPresent()
      if allowed {
        for item in deliveries {
          // 展示前必须在锁内再次核对活跃账号、磁盘密文摘要与取消状态，防止 Rust commit 后撤销/换绑竞态。
          guard isPresentationStillAuthorized(
            accountId: pointer.accountId,
            configDir: pointer.configDir,
            grantFile: grantFile,
            expectedSha256Hex: sealedSha256Hex,
            startEpoch: startEpoch
          ) else {
            break
          }
          guard let id = item["id"] as? String, !id.isEmpty else { continue }
          do {
            try await presentDelivery(item)
            presentedIds.append(id)
          } catch {
            // 仅确认系统已成功接收的通知标识。
          }
        }
      }
    }

    var acked = false
    if !presentedIds.isEmpty,
       let idsData = try? JSONSerialization.data(withJSONObject: presentedIds),
       let idsJson = String(data: idsData, encoding: .utf8) {
      acked = ackDeliveries(pointer.configDir, grantData, sealedSha256Hex, idsJson)
    }

    return PollOutcome(
      status: status,
      presentedIds: presentedIds,
      acked: acked,
      succeeded: status != "error"
    )
  }

  // MARK: - Pointer Storage

  func readPointer() -> ActivePollPointer? {
    stateLock.lock()
    defer { stateLock.unlock() }
    return readPointerUnlocked()
  }

  private func readPointerUnlocked() -> ActivePollPointer? {
    guard let url = pointerURLProvider(),
          FileManager.default.fileExists(atPath: url.path) else {
      return nil
    }
    do {
      let data = try Data(contentsOf: url)
      let pointer = try JSONDecoder().decode(ActivePollPointer.self, from: data)
      guard !pointer.accountId.isEmpty, !pointer.configDir.isEmpty else {
        try? FileManager.default.removeItem(at: url)
        return nil
      }
      return pointer
    } catch {
      try? FileManager.default.removeItem(at: url)
      return nil
    }
  }

  func writePointer(_ pointer: ActivePollPointer) throws {
    stateLock.lock()
    defer { stateLock.unlock() }
    try writePointerUnlocked(pointer)
  }

  private func writePointerUnlocked(_ pointer: ActivePollPointer) throws {
    guard !pointer.accountId.isEmpty, !pointer.configDir.isEmpty else {
      throw ManagerError.invalidArguments
    }
    guard var url = pointerURLProvider() else {
      throw ManagerError.storageUnavailable
    }
    let parent = url.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    let encoded = try JSONEncoder().encode(pointer)
    try encoded.write(
      to: url,
      options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
    )
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? url.setResourceValues(values)
  }

  @discardableResult
  func clearPointerIfMatches(accountId: String) throws -> Bool {
    stateLock.lock()
    defer { stateLock.unlock() }
    guard let url = pointerURLProvider(),
          FileManager.default.fileExists(atPath: url.path) else {
      return false
    }
    if let data = try? Data(contentsOf: url),
       let pointer = try? JSONDecoder().decode(ActivePollPointer.self, from: data),
       pointer.accountId != accountId {
      return false
    }
    do {
      try FileManager.default.removeItem(at: url)
      return true
    } catch let error as CocoaError where error.code == .fileNoSuchFile {
      return false
    }
  }

  // MARK: - Path & C-FFI Defaults

  static func grantFileURL(configDir: String, accountId: String) throws -> URL {
    try NotificationGrantStore.validateAccountId(accountId)
    guard !configDir.isEmpty, configDir.hasPrefix("/") else {
      throw ManagerError.invalidArguments
    }
    return URL(fileURLWithPath: configDir, isDirectory: true)
      .appendingPathComponent("accounts", isDirectory: true)
      .appendingPathComponent(accountId, isDirectory: true)
      .appendingPathComponent("notification-grant.enc", isDirectory: false)
  }

  static func defaultPointerURL() -> URL? {
    guard let support = try? FileManager.default.url(
      for: .applicationSupportDirectory,
      in: .userDomainMask,
      appropriateFor: nil,
      create: true
    ) else {
      return nil
    }
    return support
      .appendingPathComponent("UBAA", isDirectory: true)
      .appendingPathComponent("background-poll-active.json", isDirectory: false)
  }

  static func defaultRunPoll(
    configDir: String,
    grantData: Data,
    expectedGrantSha256Hex: String?,
    nowMs: Int64,
    budgetMs: UInt64,
    allowOcr: Bool
  ) -> String? {
    func invoke(digestPtr: UnsafePointer<CChar>?) -> String? {
      configDir.withCString { dirPtr in
        grantData.withUnsafeBytes { rawBuf in
          let basePtr = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self)
          guard let resultPtr = ubaa_bg_run_poll(
            dirPtr,
            basePtr,
            rawBuf.count,
            digestPtr,
            nowMs,
            budgetMs,
            allowOcr
          ) else {
            return nil
          }
          defer { ubaa_bg_free_string(resultPtr) }
          return String(cString: resultPtr)
        }
      }
    }
    if let digest = expectedGrantSha256Hex {
      return digest.withCString { invoke(digestPtr: $0) }
    }
    return invoke(digestPtr: nil)
  }

  static func defaultAckDeliveries(
    configDir: String,
    grantData: Data,
    expectedGrantSha256Hex: String?,
    idsJson: String
  ) -> Bool {
    func invoke(digestPtr: UnsafePointer<CChar>?) -> Bool {
      configDir.withCString { dirPtr in
        idsJson.withCString { idsPtr in
          grantData.withUnsafeBytes { rawBuf in
            let basePtr = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self)
            return ubaa_bg_ack_deliveries(dirPtr, basePtr, rawBuf.count, digestPtr, idsPtr)
          }
        }
      }
    }
    if let digest = expectedGrantSha256Hex {
      return digest.withCString { invoke(digestPtr: $0) }
    }
    return invoke(digestPtr: nil)
  }

  static func defaultRevokeAccount(configDir: String, accountId: String) -> Bool {
    configDir.withCString { dirPtr in
      accountId.withCString { accountPtr in
        ubaa_bg_revoke_account(dirPtr, accountPtr)
      }
    }
  }

  static func defaultScheduleTask(intervalSeconds: TimeInterval) -> Bool {
    let request = BGAppRefreshTaskRequest(identifier: taskIdentifier)
    request.earliestBeginDate = Date(timeIntervalSinceNow: intervalSeconds)
    do {
      try BGTaskScheduler.shared.submit(request)
      return true
    } catch {
      return false
    }
  }

  static func defaultCancelTask() {
    BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskIdentifier)
  }

  static func defaultCanPresent() async -> Bool {
    let settings = await UNUserNotificationCenter.current().notificationSettings()
    switch settings.authorizationStatus {
    case .authorized, .provisional, .ephemeral:
      return true
    default:
      return false
    }
  }
}
