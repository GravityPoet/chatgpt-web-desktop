import Foundation
import WebKit

/// Only legacy profiles named by the app's validated inventory are targets. An
/// unregistered WebKit UUID is not evidence that a store belongs to this cleanup.
struct LegacySpaceCleanupPlan: Equatable {
    let targets: [String]
    let protectedIDs: Set<String>

    init(legacy: [WebProfile], protected: [WebProfile]) throws {
        let old = Set(legacy.map(\.id)), keep = Set(protected.map(\.id))
        guard !keep.isEmpty, keep.count == protected.count, old.count == legacy.count, old.isDisjoint(with: keep),
              protected.allSatisfy({ UUID(uuidString: $0.id)?.uuidString == $0.id && $0.deviceWebCrypto != nil }),
              legacy.allSatisfy({ ($0.id == defaultProfileID || UUID(uuidString: $0.id)?.uuidString == $0.id) && $0.deviceWebCrypto == nil }) else {
            throw DeviceWebCryptoError.unavailable
        }
        // Remove the default store's contents last; that store itself cannot be removed.
        targets = old.subtracting([defaultProfileID]).sorted() + (old.contains(defaultProfileID) ? [defaultProfileID] : [])
        protectedIDs = keep
    }

    @MainActor static func current() throws -> Self {
        guard let catalog = try ProtectedSpaceCatalog.read() else { throw DeviceWebCryptoError.unavailable }
        return try Self(legacy: ProfileStore.legacyProfilesForCleanup(), protected: catalog.profiles)
    }

    @MainActor func execute(inspect: () throws -> Self, remove: (String) async throws -> Void, forget: (String) throws -> Void) async throws {
        for (index, target) in targets.enumerated() {
            let live = try inspect()
            guard live.protectedIDs == protectedIDs, live.targets == Array(targets[index...]) else { throw DeviceWebCryptoError.unavailable }
            try await remove(target)
            guard try inspect() == live else { throw DeviceWebCryptoError.unavailable }
            try forget(target)
        }
        let final = try inspect()
        guard final.protectedIDs == protectedIDs, final.targets.isEmpty else { throw DeviceWebCryptoError.unavailable }
    }

    @available(macOS 15.0, *) @MainActor static func removeWebsiteData(id: String) async throws {
        if id == defaultProfileID {
            let store = WKWebsiteDataStore.default(), types = WKWebsiteDataStore.allWebsiteDataTypes()
            await store.removeData(ofTypes: types, modifiedSince: .distantPast)
            guard await store.dataRecords(ofTypes: types).isEmpty else { throw DeviceWebCryptoError.unavailable }
        } else {
            guard let uuid = UUID(uuidString: id), uuid.uuidString == id else { throw DeviceWebCryptoError.unavailable }
            // A crash may have occurred after WebKit removed this store, before preferences were finalized.
            if await WKWebsiteDataStore.allDataStoreIdentifiers.contains(uuid) { try await WKWebsiteDataStore.remove(forIdentifier: uuid) }
            guard await !WKWebsiteDataStore.allDataStoreIdentifiers.contains(uuid) else { throw DeviceWebCryptoError.unavailable }
        }
    }
}

enum ProfileDataStoreInventory {
    static func orphanedIdentifiers(
        allIdentifiers: [UUID],
        activeProfileIDs: [String]
    ) -> [UUID] {
        let activeIdentifiers = Set(activeProfileIDs.compactMap(UUID.init(uuidString:)))
        return Array(Set(allIdentifiers).subtracting(activeIdentifiers))
            .sorted { $0.uuidString < $1.uuidString }
    }
}
