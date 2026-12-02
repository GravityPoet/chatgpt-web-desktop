import XCTest
@testable import ChatGPTSwiftWeb

final class ProfileDataStoreInventoryTests: XCTestCase {
    // Exercise the deletion decision and ordering with an injected remover, not actual
    // user stores, a live default WebKit directory, or irreversible filesystem calls.
    @MainActor func testLegacyCleanupTargetsOnlyRegisteredSpacesAndRefusesOverlap() async throws {
        let legacy = [defaultProfileID, UUID().uuidString].map { WebProfile(id: $0, name: "old", createdAt: Date()) }
        let protected = [WebProfile(id: UUID().uuidString, name: "keep", createdAt: Date(), deviceWebCrypto: .init(enclaveRepresentation: Data([1]), peerPublicKey: Data([4])))]
        var remaining = legacy, operations = [String]()
        let inspect = { try LegacySpaceCleanupPlan(legacy: remaining, protected: protected) }
        let plan = try inspect()
        XCTAssertThrowsError(try LegacySpaceCleanupPlan(legacy: legacy + protected, protected: protected))
        XCTAssertThrowsError(try LegacySpaceCleanupPlan(legacy: legacy + [legacy[0]], protected: protected))
        XCTAssertThrowsError(try LegacySpaceCleanupPlan(legacy: legacy, protected: []))
        try await plan.execute(inspect: inspect, remove: { operations.append("remove:" + $0) }, forget: { id in
            operations.append("forget:" + id); remaining.removeAll { $0.id == id }
        })
        XCTAssertEqual(operations, ["remove:" + legacy[1].id, "forget:" + legacy[1].id, "remove:default", "forget:default"])
        XCTAssertEqual(try inspect().protectedIDs, Set([protected[0].id])); XCTAssertTrue(remaining.isEmpty)
    }

    @MainActor func testLegacyCleanupStopsOnFailureOrInventoryDrift() async throws {
        let old = WebProfile(id: UUID().uuidString, name: "old", createdAt: Date())
        let keep = WebProfile(id: UUID().uuidString, name: "keep", createdAt: Date(), deviceWebCrypto: .init(enclaveRepresentation: Data([1]), peerPublicKey: Data([4])))
        let plan = try LegacySpaceCleanupPlan(legacy: [old], protected: [keep]); var forgot = false, started = false
        do { try await plan.execute(inspect: { plan }, remove: { _ in throw DeviceWebCryptoError.unavailable }, forget: { _ in forgot = true }); XCTFail("failed remover must stop cleanup") } catch {}
        XCTAssertFalse(forgot)
        let changed = try LegacySpaceCleanupPlan(legacy: [], protected: [keep])
        do { try await plan.execute(inspect: { changed }, remove: { _ in started = true }, forget: { _ in forgot = true }); XCTFail("stale plan used") } catch {}
        XCTAssertFalse(started); XCTAssertFalse(forgot)
        var live = plan
        do { try await plan.execute(inspect: { live }, remove: { _ in live = changed }, forget: { _ in forgot = true }); XCTFail("post-removal drift missed") } catch {}
        XCTAssertFalse(forgot)
    }

    func testFindsOnlyIdentifiersNotBackedByAnActiveProfile() {
        let active = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let orphan = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!

        let result = ProfileDataStoreInventory.orphanedIdentifiers(
            allIdentifiers: [orphan, active],
            activeProfileIDs: ["default", active.uuidString]
        )

        XCTAssertEqual(result, [orphan])
    }

    func testDeduplicatesAndSortsOrphanedIdentifiers() {
        let later = UUID(uuidString: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB")!
        let earlier = UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!

        let result = ProfileDataStoreInventory.orphanedIdentifiers(
            allIdentifiers: [later, earlier, later],
            activeProfileIDs: ["not-a-uuid"]
        )

        XCTAssertEqual(result, [earlier, later])
    }
}
