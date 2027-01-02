import CryptoKit
import Darwin
import Foundation
import Security

/// 后台通知授权包硬件密封存储（专供 `<config_dir>/accounts/<id>/notification-grant.enc`，
/// 仅编译进 Runner / RunnerTests，绝不进入 ScheduleWidget，绝不使用 AppGroup 或明文密钥文件）。
/// 使用 Runner 私有 Keychain（32B 随机密钥，`AfterFirstUnlockThisDeviceOnly`）+ CryptoKit AES-256-GCM
/// （`[1] + 12B nonce + ct + 16B tag`，AAD 绑定 `ubaa.notification.grant.v1:<accountId>`）。
final class NotificationGrantStore {
    static let shared = NotificationGrantStore()

    private static let version: UInt8 = 1
    private static let nonceSize = 12
    private static let tagSize = 16
    private static let minEnvelopeSize = 1 + nonceSize + tagSize
    private static let envelopeOverhead = 64
    private static let limit = 1 * 1024 * 1024
    private static let keychainService = "cn.edu.ubaa.notification-grant"
    private static let aadPrefix = "ubaa.notification.grant.v1:"
    private static let grantLockFileName = ".notification-grant.lock"

    private static let queue = DispatchQueue(label: "cn.edu.ubaa.notification-grant-store")

    enum StoreError: Error {
        case invalidAccount
        case unavailable
        case corrupt
    }

    init() {}

    // MARK: - Public API

    func write(accountId: String, fileURL: URL, plaintext: Data) throws {
        try Self.queue.sync {
            try Self.validateAccountId(accountId)
            guard plaintext.count <= Self.limit else { throw StoreError.corrupt }
            let parent = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            try withGrantFileLock(for: fileURL, createIfMissing: true) {
                let key = try loadKey(accountId: accountId)
                let sealed = try Self.seal(key: key, accountId: accountId, plaintext: plaintext)
                try sealed.write(
                    to: fileURL,
                    options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
                )
                var target = fileURL
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try? target.setResourceValues(values)
            }
        }
    }

    func read(accountId: String, fileURL: URL) throws -> Data? {
        try readWithSha256(accountId: accountId, fileURL: fileURL)?.plaintext
    }

    func readWithSha256(accountId: String, fileURL: URL) throws -> (plaintext: Data, sealedSha256Hex: String)? {
        try Self.queue.sync {
            try Self.validateAccountId(accountId)
            return try withGrantFileLock(for: fileURL, createIfMissing: false) {
                guard let bytes = try readFile(at: fileURL) else { return nil }
                let digestHex = Self.sha256Hex(bytes)
                guard let key = try loadExistingKey(accountId: accountId) else { return nil }
                let plaintext = try Self.open(key: key, accountId: accountId, data: bytes)
                return (plaintext: plaintext, sealedSha256Hex: digestHex)
            }
        }
    }

    func readSealedSha256Hex(fileURL: URL) throws -> String? {
        try Self.queue.sync {
            try withGrantFileLock(for: fileURL, createIfMissing: false) {
                guard let bytes = try readFile(at: fileURL) else { return nil }
                return Self.sha256Hex(bytes)
            }
        }
    }

    func delete(accountId: String, fileURL: URL) throws {
        try Self.queue.sync {
            try Self.validateAccountId(accountId)
            let fileExisted = FileManager.default.fileExists(atPath: fileURL.path)
            var firstError: Error?
            do {
                let query = try Self.keychainQuery(accountId: accountId)
                let status = SecItemDelete(query as CFDictionary)
                let allowedMissingEntitlement = status == errSecMissingEntitlement && !fileExisted
                guard status == errSecSuccess || status == errSecItemNotFound || allowedMissingEntitlement else {
                    throw StoreError.unavailable
                }
            } catch {
                firstError = error
            }
            do {
                try withGrantFileLock(for: fileURL, createIfMissing: false) {
                    do {
                        try FileManager.default.removeItem(at: fileURL)
                    } catch let error as CocoaError where error.code == .fileNoSuchFile {
                        // 文件已不存在。
                    }
                }
            } catch {
                if firstError == nil { firstError = error }
            }
            if let firstError { throw firstError }
        }
    }

    private func withGrantFileLock<T>(
        for fileURL: URL,
        createIfMissing: Bool,
        _ body: () throws -> T
    ) throws -> T {
        let parent = fileURL.deletingLastPathComponent()
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: parent.path, isDirectory: &isDir),
              isDir.boolValue else {
            return try body()
        }
        let lockURL = parent.appendingPathComponent(Self.grantLockFileName, isDirectory: false)
        if !createIfMissing && !FileManager.default.fileExists(atPath: lockURL.path) {
            return try body()
        }
        let fd = Darwin.open(lockURL.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_EXLOCK, 0o600)
        guard fd >= 0 else {
            throw StoreError.unavailable
        }
        defer {
            _ = Darwin.close(fd)
        }
        return try body()
    }

    // MARK: - Crypto & Keychain Helpers

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func validateAccountId(_ accountId: String) throws {
        guard !accountId.isEmpty,
              accountId.count <= 128,
              !accountId.contains(":"),
              !accountId.contains("/"),
              !accountId.contains("\\"),
              !accountId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            throw StoreError.invalidAccount
        }
    }

    static func keychainAccount(for accountId: String) throws -> String {
        try validateAccountId(accountId)
        return "\(keychainService).\(accountId)"
    }

    static func aad(for accountId: String) throws -> Data {
        try validateAccountId(accountId)
        return Data("\(aadPrefix)\(accountId)".utf8)
    }

    static func seal(key: SymmetricKey, accountId: String, plaintext: Data) throws -> Data {
        guard plaintext.count <= limit else { throw StoreError.corrupt }
        let associated = try aad(for: accountId)
        let sealed = try AES.GCM.seal(plaintext, using: key, authenticating: associated)
        let nonceData = Data(sealed.nonce)
        guard nonceData.count == nonceSize, sealed.tag.count == tagSize else {
            throw StoreError.corrupt
        }
        return Data([version]) + nonceData + sealed.ciphertext + sealed.tag
    }

    static func open(key: SymmetricKey, accountId: String, data: Data) throws -> Data {
        let associated = try aad(for: accountId)
        guard data.count >= minEnvelopeSize,
              data.count <= limit + envelopeOverhead,
              data.first == version
        else {
            throw StoreError.corrupt
        }
        do {
            let start = data.startIndex
            let ctStart = start + 1 + nonceSize
            let tagStart = data.endIndex - tagSize
            let nonce = try AES.GCM.Nonce(data: data[(start + 1)..<ctStart])
            let sealed = try AES.GCM.SealedBox(
                nonce: nonce,
                ciphertext: data[ctStart..<tagStart],
                tag: data[tagStart..<data.endIndex]
            )
            return try AES.GCM.open(sealed, using: key, authenticating: associated)
        } catch {
            throw StoreError.corrupt
        }
    }

    private static func keychainQuery(accountId: String) throws -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: try keychainAccount(for: accountId),
        ]
    }

    private func loadExistingKey(accountId: String) throws -> SymmetricKey? {
        var lookup = try Self.keychainQuery(accountId: accountId)
        lookup[kSecReturnData as String] = true
        var item: CFTypeRef?
        switch SecItemCopyMatching(lookup as CFDictionary, &item) {
        case errSecSuccess:
            guard let data = item as? Data, data.count == 32 else {
                throw StoreError.corrupt
            }
            return SymmetricKey(data: data)
        case errSecItemNotFound:
            return nil
        default:
            throw StoreError.unavailable
        }
    }

    private func loadKey(accountId: String) throws -> SymmetricKey {
        if let existing = try loadExistingKey(accountId: accountId) {
            return existing
        }
        var keyData = Data(count: 32)
        defer { keyData.resetBytes(in: 0..<keyData.count) }
        let randomStatus = keyData.withUnsafeMutableBytes { buffer -> OSStatus in
            guard let base = buffer.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, buffer.count, base)
        }
        guard randomStatus == errSecSuccess else {
            throw StoreError.unavailable
        }
        var add = try Self.keychainQuery(accountId: accountId)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        add[kSecValueData as String] = keyData
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw StoreError.unavailable
        }
        return SymmetricKey(data: keyData)
    }

    private func readFile(at url: URL) throws -> Data? {
        do {
            return try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        } catch {
            throw StoreError.unavailable
        }
    }
}
