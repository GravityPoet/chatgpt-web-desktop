import Foundation
import WebKit

/// One atomic record for the credentials and selections of every *usable* persistent
/// space. Never write a v2-only identifier into a preference understood by older apps.
struct ProtectedSpaceCatalog: Codable {
    static let key = "ChatGPTSwiftWeb.DeviceSpaces.v2"
    static let enrolledKey = key + ".Initialized"
    private static let limit = 128
    var profiles: [WebProfile]
    var currentID: String
    var startupID: String

    static func read(from defaults: UserDefaults = .standard) throws -> Self? {
        guard let raw = defaults.object(forKey: key) else {
            if defaults.bool(forKey: enrolledKey) { throw DeviceWebCryptoError.unavailable }
            return nil
        }
        guard let data = raw as? Data, data.count <= 1_048_576,
              let catalog = try? JSONDecoder().decode(Self.self, from: data), catalog.isValid else {
            throw DeviceWebCryptoError.unavailable
        }
        return catalog
    }

    func write(to defaults: UserDefaults = .standard) throws {
        guard isValid else { throw DeviceWebCryptoError.unavailable }
        let data = try JSONEncoder().encode(self)
        guard data.count <= 1_048_576 else { throw DeviceWebCryptoError.unavailable }
        defaults.set(data, forKey: Self.key)
        guard defaults.data(forKey: Self.key) == data else { throw DeviceWebCryptoError.unavailable }
        defaults.set(true, forKey: Self.enrolledKey)
    }

    private var isValid: Bool {
        let ids = Set(profiles.map(\.id))
        return (1...Self.limit).contains(profiles.count) && ids.count == profiles.count && ids.contains(currentID) && ids.contains(startupID)
            && profiles.allSatisfy { profile in
                guard let key = profile.deviceWebCrypto else { return false }
                return UUID(uuidString: profile.id)?.uuidString == profile.id && Self.validName(profile.name)
                    && !key.enclaveRepresentation.isEmpty && key.enclaveRepresentation.count <= 16_384
                    && key.peerPublicKey.count == 65 && key.peerPublicKey.first == 4
            }
    }

    static func validName(_ name: String) -> Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 256
            && !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    @available(macOS 15.0, *) @MainActor
    static func provision(named name: String, excluding ids: Set<String>) throws -> WebProfile {
        guard validName(name) else { throw DeviceWebCryptoError.unavailable }
        let id = UUID()
        guard !ids.contains(id.uuidString) else { throw DeviceWebCryptoError.unavailable }
        let key = try DeviceWebCryptoCredential.create()
        try DeviceWebCrypto.install(on: WKWebsiteDataStore(forIdentifier: id), profileID: id, credential: key)
        return WebProfile(id: id.uuidString, name: name, createdAt: Date(), deviceWebCrypto: key)
    }

    @available(macOS 15.0, *) @MainActor
    mutating func add(named name: String, legacyIDs: Set<String>) throws -> WebProfile {
        guard profiles.count < Self.limit, !profiles.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { throw DeviceWebCryptoError.unavailable }
        let profile = try Self.provision(named: name, excluding: legacyIDs.union(profiles.map(\.id)))
        profiles.append(profile)
        return profile
    }

    /// The first registered protected store is always the safe replacement for a deleted
    /// secondary store, including after an interrupted deletion. It is never the legacy `.default()`.
    mutating func forget(_ id: String) throws {
        guard let first = profiles.first, first.id != id,
              let index = profiles.firstIndex(where: { $0.id == id }) else { throw DeviceWebCryptoError.unavailable }
        profiles.remove(at: index)
        if currentID == id { currentID = first.id }
        if startupID == id { startupID = first.id }
    }
}
