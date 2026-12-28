import Foundation
import NOOPPipeline
import Security

/// Only the owner of this installation, original library and paired source can share.
struct StravaOwner: Codable, Equatable, Sendable {
    let source: String
    let peripheral: UUID

    init?(session: SourceSession, original: Bool, allowed: Bool) {
        guard allowed, original, !session.store.isIsolated, session.source.kind == "liveBLE",
              let id = session.source.peripheralID else { return nil }
        source = session.id
        peripheral = id
    }
}

struct RunPermissions: Codable, Sendable, Equatable {
    enum Choice { case automatic, route, heart, useStravaVisibility }
    private(set) var epoch = UUID()
    private var automatic: Date?
    private var route: Date?
    private var heart: Date?
    private var visibility: Date?

    func enabled(_ choice: Choice) -> Bool {
        switch choice {
        case .automatic: automatic != nil
        case .route: route != nil
        case .heart: heart != nil
        case .useStravaVisibility: visibility != nil
        }
    }

    mutating func set(_ choice: Choice, enabled: Bool, at now: Date) {
        guard enabled != self.enabled(choice) else { return }
        let from = enabled ? now : nil
        switch choice {
        case .automatic:
            epoch = UUID()
            automatic = from
        case .route: route = from
        case .heart: heart = from
        case .useStravaVisibility: visibility = from
        }
    }

    /// Enabling a new field later never widens a saved or ongoing run.
    func forRun(start: Date) -> RunSharing? {
        guard let automatic, start > automatic else { return nil }
        return RunSharing(id: epoch, since: automatic,
                          route: route.map { start > $0 } ?? false,
                          heart: heart.map { start > $0 } ?? false,
                          privateOnly: visibility.map { start <= $0 } ?? true)
    }

    func allowed(_ post: RunPost) -> RunSharing? {
        guard let current = forRun(start: post.start), current.id == post.sharing.id,
              current.since == post.sharing.since else { return nil }
        return RunSharing(id: epoch, since: current.since,
                          route: current.route && post.sharing.route,
                          heart: current.heart && post.sharing.heart,
                          privateOnly: current.privateOnly || post.sharing.privateOnly)
    }
}

struct StravaAccount: Codable, Sendable, Equatable {
    let installation: UUID
    let owner: StravaOwner
    let client: StravaClient
    var grant: StravaGrant
    var choices = RunPermissions()
    var lastPosted: Date?
    var limitedUntil: Date?
    var refreshRequired = false
    /// Optional for registrations saved before the durable sign-in hold.
    var needsAuthorization: Bool?
}

protocol StravaAccountStore: Sendable {
    var registered: Bool { get }
    func load() async throws -> StravaAccount?
    func save(_ value: StravaAccount) async throws
    func remove() async throws
}

/// One private registration on this iPhone. The marker in app defaults is random,
/// contains no credentials, and disappears on reinstall. Keychain calls stay off the UI thread.
actor StravaVault: StravaAccountStore {
    private let marker = "noop.strava.registration"
    private var identity: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.eastonplace.noop.strava",
         kSecAttrAccount as String: "personal",
         kSecAttrSynchronizable as String: false]
    }

    nonisolated var registered: Bool {
        UserDefaults.standard.string(forKey: "noop.strava.registration") != nil
    }

    func load() throws -> StravaAccount? {
        guard let id = UserDefaults.standard.string(forKey: marker) else { return nil }
        var query = identity
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            UserDefaults.standard.removeObject(forKey: marker)
            return nil
        }
        guard status == errSecSuccess else { throw StravaError.storage }
        guard let bytes = result as? Data,
              let value = try? JSONDecoder().decode(StravaAccount.self, from: bytes),
              value.installation.uuidString == id else { throw StravaError.unreadable }
        return value
    }

    func save(_ value: StravaAccount) throws {
        let secret: [String: Any] = [
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: try JSONEncoder().encode(value)
        ]
        var status = SecItemUpdate(identity as CFDictionary, secret as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(identity.merging(secret, uniquingKeysWith: { _, new in new }) as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw StravaError.storage }
        UserDefaults.standard.set(value.installation.uuidString, forKey: marker)
    }

    func remove() throws {
        let result = SecItemDelete(identity as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw StravaError.storage }
        UserDefaults.standard.removeObject(forKey: marker)
    }
}
