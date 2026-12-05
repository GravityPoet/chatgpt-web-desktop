import AppKit
import CryptoKit
import WebKit
import XCTest
@testable import ChatGPTSwiftWeb

// Existing window fixtures expect construction to succeed. In the product, callers handle
// failure before loading a page rather than continuing with WebKit's fallback keychain.
extension BrowserWindowController {
    convenience init(initialURL: URL?, title: String, isPopup: Bool, persistent: Bool = true, profileID: String? = nil,
                     configuration: WKWebViewConfiguration? = nil, closeHandler: (() -> Void)? = nil, isQuickWindow: Bool = false) {
        do {
            try self.init(opening: initialURL, title: title, isPopup: isPopup, persistent: persistent,
                          profileID: profileID, configuration: configuration, closeHandler: closeHandler, isQuickWindow: isQuickWindow)
        } catch { fatalError("WebView test fixture could not be constructed: \(error)") }
    }
}

@MainActor
final class DeviceWebCryptoTests: XCTestCase {
    func testNonExtractableKeySurvivesIndexedDBRoundTripInProtectedWindow() async throws {
        guard #available(macOS 15.0, *), SecureEnclave.isAvailable else { throw XCTSkip("Requires macOS 15 and Secure Enclave") }
        let credential = try DeviceWebCryptoCredential.create()
        let id = UUID()
        let store = WKWebsiteDataStore(forIdentifier: id)
        try DeviceWebCrypto.install(on: store, profileID: id, credential: credential)
        try DeviceWebCrypto.install(on: store, profileID: id, credential: credential) // popup shares the store and its delegate
        let config = WKWebViewConfiguration()
        config.websiteDataStore = store
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 320, height: 200), configuration: config)
        view.loadHTMLString("<body data-fixture='ready'></body>", baseURL: URL(string: "https://synthetic.invalid/"))
        var ready = false
        for _ in 0..<100 {
            if (try? await view.evaluateJavaScript("document.body?.dataset.fixture ?? ''")) as? String == "ready" { ready = true; break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(ready)
        let verified = try await view.callAsyncJavaScript("""
        const req = r => new Promise((ok,no) => {r.onsuccess=()=>ok(r.result); r.onerror=()=>no(r.error)});
        const open = indexedDB.open('fixture',1); open.onupgradeneeded=()=>open.result.createObjectStore('items'); const db=await req(open);
        const key=await crypto.subtle.generateKey({name:'AES-GCM',length:128}, false, ['encrypt','decrypt']);
        const iv=crypto.getRandomValues(new Uint8Array(12)), text='unchanged fixture';
        const ct=await crypto.subtle.encrypt({name:'AES-GCM',iv},key,new TextEncoder().encode(text));
        await new Promise((ok,no)=>{const t=db.transaction('items','readwrite'); t.oncomplete=ok; t.onabort=()=>no(t.error); t.objectStore('items').put(key,'k')});
        const restored=await req(db.transaction('items').objectStore('items').get('k')); db.close();
        return !restored.extractable && new TextDecoder().decode(await crypto.subtle.decrypt({name:'AES-GCM',iv},restored,ct))===text;
        """, arguments: [:], in: nil, contentWorld: .page)
        XCTAssertEqual(verified as? Bool, true)
    }

    func testInvalidCredentialDoesNotSubstituteAKeyOrAttachToAnotherStore() throws {
        guard #available(macOS 15.0, *) else { throw XCTSkip("Requires macOS 15") }
        let id = UUID(), broken = DeviceWebCryptoCredential(enclaveRepresentation: Data(), peerPublicKey: Data())
        let store = WKWebsiteDataStore(forIdentifier: id)
        XCTAssertThrowsError(try DeviceWebCrypto.install(on: store, profileID: id, credential: broken))
        XCTAssertThrowsError(try DeviceWebCrypto.install(on: store, profileID: UUID(), credential: broken))
        XCTAssertThrowsError(try DeviceWebCrypto.installForPrivateSession(on: store))
        XCTAssertNil(store.perform(NSSelectorFromString("_delegate"))?.takeUnretainedValue())
    }

    func testUpgradePreservesOriginalCredentialAndEveryNewSpaceHasItsOwnStoreAndKey() throws {
        guard #available(macOS 15.0, *), SecureEnclave.isAvailable else { throw XCTSkip("Requires macOS 15 and Secure Enclave") }
        let def = UserDefaults.standard
        let keys = [profilesDefaultsKey, startupProfileDefaultsKey, currentProfileDefaultsKey,
                    "ChatGPTSwiftWeb.DeviceSpace.v1", "ChatGPTSwiftWeb.DeviceSpace.v1.Current", "ChatGPTSwiftWeb.DeviceSpace.v1.Startup",
                    ProtectedSpaceCatalog.key, ProtectedSpaceCatalog.enrolledKey]
        let before = keys.map { def.object(forKey: $0) }
        defer { for (key, value) in zip(keys, before) { if let value {def.set(value, forKey: key)} else {def.removeObject(forKey: key)} } }
        for key in keys { def.removeObject(forKey: key) }
        let legacy = WebProfile(id: UUID().uuidString, name: "Existing fixture", createdAt: Date())
        ProfileStore.save([WebProfile(id: defaultProfileID, name: "默认", createdAt: Date()), legacy]); ProfileStore.setCurrentProfileID(legacy.id)
        XCTAssertTrue(ProfileStore.setStartupProfileID(legacy.id))
        // A common real configuration: the most recently used legacy space isn't the
        // nominated legacy startup space. Choosing the new mode must not rewrite either.
        ProfileStore.setCurrentProfileID(defaultProfileID)
        let legacyData = def.data(forKey: profilesDefaultsKey)
        let original = WebProfile(id: UUID().uuidString, name: "Protected fixture", createdAt: Date(), deviceWebCrypto: try .create())
        let originalData = try JSONEncoder().encode(original)
        def.set(originalData, forKey: "ChatGPTSwiftWeb.DeviceSpace.v1")
        try ProfileStore.selectStartupProfile(requestDeviceSpace: false)
        let first = ProfileStore.currentProfile()
        XCTAssertEqual(first.id, original.id); XCTAssertEqual(first.deviceWebCrypto, original.deviceWebCrypto)
        XCTAssertEqual(ProfileStore.loadProfiles().map(\.id), [original.id]); XCTAssertEqual(ProfileStore.startupProfileID(), first.id)
        let second = try ProfileStore.createProtectedProfile(named: "Second fixture")
        let third = try ProfileStore.createProtectedProfile(named: "Third fixture")
        defer {
            ProfileStore.removeAllMetadata(for: original.id)
            ProfileStore.removeAllMetadata(for: second.id)
            ProfileStore.removeAllMetadata(for: third.id)
        }
        XCTAssertEqual(Set(ProfileStore.loadProfiles().map(\.id)), Set([original.id, second.id, third.id]))
        XCTAssertNotNil(second.deviceWebCrypto); XCTAssertNotNil(third.deviceWebCrypto)
        XCTAssertNotEqual(second.deviceWebCrypto, first.deviceWebCrypto); XCTAssertNotEqual(second.deviceWebCrypto, third.deviceWebCrypto)
        XCTAssertThrowsError(try ProfileStore.createProtectedProfile(named: "SECOND FIXTURE"))
        XCTAssertThrowsError(try ProfileStore.rename(id: second.id, to: first.name))
        let renamed = try ProfileStore.rename(id: second.id, to: "Renamed fixture")
        XCTAssertEqual(renamed.deviceWebCrypto, second.deviceWebCrypto)
        XCTAssertTrue(ProfileStore.setStartupProfileID(third.id)); ProfileStore.setCurrentProfileID(second.id)
        XCTAssertEqual(ProfileStore.currentProfileID(), second.id)
        try ProfileStore.selectStartupProfile(requestDeviceSpace: false)
        XCTAssertEqual(ProfileStore.currentProfileID(), third.id)
        XCTAssertEqual(try ProfileStore.deviceCredential(for: third.id), third.deviceWebCrypto)
        XCTAssertThrowsError(try ProfileStore.forgetDeviceProfileAfterDeletion(id: original.id))
        try ProfileStore.forgetDeviceProfileAfterDeletion(id: third.id) // metadata only, no WebKit data removed
        XCTAssertEqual(ProfileStore.currentProfileID(), first.id); XCTAssertEqual(ProfileStore.startupProfileID(), first.id)
        XCTAssertEqual(ProfileStore.loadProfiles().map(\.id), [original.id, second.id]); XCTAssertEqual(def.data(forKey: "ChatGPTSwiftWeb.DeviceSpace.v1"), originalData)
        XCTAssertEqual(def.data(forKey: profilesDefaultsKey), legacyData)
        XCTAssertEqual(def.string(forKey: startupProfileDefaultsKey), legacy.id); XCTAssertEqual(def.string(forKey: currentProfileDefaultsKey), defaultProfileID)
        // Retired stores stay untouched and cannot become a live, unprotected window.
        XCTAssertFalse(ProfileStore.setCurrentProfileID(legacy.id)); XCTAssertEqual(ProfileStore.currentProfileID(), first.id)
        XCTAssertFalse(ProfileStore.setStartupProfileID(legacy.id))
        let legacyStore = WKWebsiteDataStore(forIdentifier: try XCTUnwrap(UUID(uuidString: legacy.id)))
        XCTAssertThrowsError(try BrowserWindowController.prepareWebCrypto(on: legacyStore, persistent: true, profileID: legacy.id))
        XCTAssertThrowsError(try BrowserWindowController.prepareWebCrypto(on: .default(), persistent: true, profileID: defaultProfileID))
        XCTAssertEqual(Set(try ProfileStore.legacyProfilesForCleanup().map(\.id)), Set([defaultProfileID, legacy.id]))
        XCTAssertNil(legacyStore.perform(NSSelectorFromString("_delegate"))?.takeUnretainedValue())
        def.set(Data([0]), forKey: ProtectedSpaceCatalog.key)
        XCTAssertThrowsError(try ProfileStore.selectStartupProfile(requestDeviceSpace: false))
        XCTAssertFalse(ProfileStore.deviceProfileInventoryReadable)
        XCTAssertThrowsError(try ProfileStore.deviceCredential(for: first.id))
        XCTAssertThrowsError(try ProfileStore.legacyProfilesForCleanup())
        XCTAssertEqual(def.data(forKey: ProtectedSpaceCatalog.key), Data([0]))
        def.removeObject(forKey: ProtectedSpaceCatalog.key)
        XCTAssertThrowsError(try ProfileStore.selectStartupProfile(requestDeviceSpace: false), "Must not recreate a missing catalog after enrollment")
    }

    func testFreshStartupCreatesProtectedDefaultAndClonedOrImportedOptionsNeverCopyCredentials() throws {
        guard #available(macOS 15.0, *), SecureEnclave.isAvailable else { throw XCTSkip("Requires macOS 15 and Secure Enclave") }
        let def = UserDefaults.standard
        let keys = [profilesDefaultsKey, startupProfileDefaultsKey, currentProfileDefaultsKey, "ChatGPTSwiftWeb.DeviceSpace.v1",
                    "ChatGPTSwiftWeb.DeviceSpace.v1.Current", "ChatGPTSwiftWeb.DeviceSpace.v1.Startup", ProtectedSpaceCatalog.key, ProtectedSpaceCatalog.enrolledKey]
        let before = keys.map { def.object(forKey: $0) }
        defer { for (key, value) in zip(keys, before) { if let value { def.set(value, forKey: key) } else { def.removeObject(forKey: key) } } }
        for key in keys { def.removeObject(forKey: key) }
        try ProfileStore.selectStartupProfile(requestDeviceSpace: false)
        let root = ProfileStore.currentProfile()
        XCTAssertNotNil(root.deviceWebCrypto); XCTAssertNotEqual(root.id, defaultProfileID); XCTAssertEqual(ProfileStore.loadProfiles().count, 1)
        let homepage = try XCTUnwrap(URL(string: "https://synthetic.invalid/"))
        ProfileStore.setHomepage(homepage, for: root.id); ProfileStore.setEnhancedPrivacyEnabled(true, for: root.id)
        defer { ProfileStore.removeAllMetadata(for: root.id) }
        XCTAssertThrowsError(try ProfileStore.createProtectedProfile(named: "Unregistered", settings: .clone(UUID().uuidString)))
        let clone = try ProfileStore.createProtectedProfile(named: "Clone", settings: .clone(root.id))
        let config = ProfileExportDocument(schemaVersion: 1, exportedAt: Date(), sourceProfileID: root.id, name: "Import", homepage: homepage.absoluteString,
                                           fingerprint: nil, fingerprintDisabled: true, enhancedPrivacyEnabled: true)
        let json = try JSONEncoder().encode(config)
        XCTAssertFalse(String(decoding: json, as: UTF8.self).contains("enclaveRepresentation"))
        let imported = try JSONDecoder().decode(ProfileExportDocument.self, from: json)
        let importedSpace = try ProfileStore.createProtectedProfile(named: imported.name, settings: .imported(imported))
        for profile in [clone, importedSpace] {
            defer { ProfileStore.removeAllMetadata(for: profile.id) }
            XCTAssertEqual(ProfileStore.homepageURL(for: profile.id), homepage); XCTAssertTrue(ProfileStore.isEnhancedPrivacyEnabled(for: profile.id))
            XCTAssertEqual(try ProfileStore.deviceCredential(for: profile.id), profile.deviceWebCrypto); XCTAssertNotNil(profile.deviceWebCrypto)
            let store = WKWebsiteDataStore(forIdentifier: try XCTUnwrap(UUID(uuidString: profile.id)))
            try BrowserWindowController.prepareWebCrypto(on: store, persistent: true, profileID: profile.id)
            XCTAssertNotNil(store.perform(NSSelectorFromString("_delegate"))?.takeUnretainedValue())
            XCTAssertThrowsError(try DeviceWebCrypto.install(on: store, profileID: try XCTUnwrap(UUID(uuidString: profile.id)), credential: try XCTUnwrap(root.deviceWebCrypto)))
        }
        XCTAssertNotEqual(clone.deviceWebCrypto, importedSpace.deviceWebCrypto); XCTAssertNotEqual(importedSpace.deviceWebCrypto, root.deviceWebCrypto)
        XCTAssertTrue(try ProfileStore.legacyProfilesForCleanup().isEmpty)
    }
}
