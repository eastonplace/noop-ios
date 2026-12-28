import CryptoKit
import Foundation
import NOOPStorage
import NOOPLogic
import NOOPBluetooth

/// Immutable capability. Capture this value before scheduling any asynchronous side effect.
public struct SourceSession: Sendable {
    public let store: HealthStore
    public let source: Source
    public let token: SourceToken
    public var id: String { token.id }
    public var isFive: Bool { source.model.contains("5") || source.model.uppercased().contains("MG") }

    public init(store: HealthStore, source: Source, token: SourceToken) throws {
        guard source.id == token.id, !source.archived else { throw StorageError.staleSource }
        self.store = store
        self.source = source
        self.token = token
    }

    public static func current(in store: HealthStore) async throws -> Self? {
        guard let token = try await store.currentToken(),
              let source = try await store.activeSource() else { return nil }
        let session = try Self(store: store, source: source, token: token)
        try await session.check()
        return session
    }

    public static func activate(_ source: Source, in store: HealthStore) async throws -> Self {
        let token = try await store.activate(source)
        return try Self(store: store, source: source, token: token)
    }

    public func check() async throws {
        try Task.checkCancellation()
        guard try await store.currentToken() == token else { throw StorageError.staleSource }
    }

    public func data(in group: String, for name: String) async throws -> Data? {
        let value = try await store.blob(namespace: group, id: name, source: id)
        try await check()
        return value
    }

    public func set(_ value: Data?, in group: String, for name: String) async throws {
        try await store.putBlob(value, namespace: group, id: name, for: token)
    }

    public func load<T: Decodable & Sendable>(_ type: T.Type, in group: String, for name: String) async throws -> T? {
        guard let data = try await data(in: group, for: name) else { return nil }
        return try JSONDecoder().decode(type, from: data)
    }

    public func save<T: Encodable & Sendable>(_ value: T, in group: String, for name: String) async throws {
        try await set(JSONEncoder().encode(value), in: group, for: name)
    }

    public func journal(on day: String) async throws -> JournalEntry {
        let entry = try await store.journal(day: day, source: id)
        try await check()
        return entry
    }

    public func update(_ entry: JournalEntry, replacing original: JournalEntry) async throws {
        try await store.save(entry, for: token, replacing: original)
    }
}

public enum StoreLocation {
    /// Use the prior database directly as a read-only source. No copy or in-place schema change on launch.
    public static func open(under root: URL) async throws -> HealthStore {
        try Task.checkCancellation()
        return try HealthStore.openSelected(under: root)
    }
}

extension Data {
    public var contentID: String {
        SHA256.hash(data: self).map { String(format: "%02x", $0) }.joined()
    }
}
