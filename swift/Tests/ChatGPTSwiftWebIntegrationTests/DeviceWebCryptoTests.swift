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

    func testOpeningProtectedSpaceIsIdempotentAndLeavesLegacyProfilesAndSelectionsIntact() throws {
        guard #available(macOS 15.0, *), SecureEnclave.isAvailable else { throw XCTSkip("Requires macOS 15 and Secure Enclave") }
        let def = UserDefaults.standard
        let keys = [profilesDefaultsKey, startupProfileDefaultsKey, currentProfileDefaultsKey,
                    "ChatGPTSwiftWeb.DeviceSpace.v1", "ChatGPTSwiftWeb.DeviceSpace.v1.Current", "ChatGPTSwiftWeb.DeviceSpace.v1.Startup"]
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
        try ProfileStore.selectStartupProfile(requestDeviceSpace: true)
        let first = ProfileStore.currentProfile()
        XCTAssertNotNil(first.deviceWebCrypto); XCTAssertNotEqual(first.id, legacy.id); XCTAssertEqual(ProfileStore.startupProfileID(), first.id)
        try ProfileStore.selectStartupProfile(requestDeviceSpace: false) // ordinary subsequent launch
        XCTAssertEqual(ProfileStore.currentProfileID(), first.id); XCTAssertEqual(ProfileStore.loadProfiles().count, 3)
        XCTAssertEqual(def.data(forKey: profilesDefaultsKey), legacyData)
        XCTAssertEqual(def.string(forKey: startupProfileDefaultsKey), legacy.id); XCTAssertEqual(def.string(forKey: currentProfileDefaultsKey), defaultProfileID)
        // Legacy identifiers remain selectable and do not acquire the delegate.
        ProfileStore.setCurrentProfileID(legacy.id); XCTAssertEqual(ProfileStore.currentProfileID(), legacy.id)
        XCTAssertTrue(ProfileStore.setStartupProfileID(legacy.id)); XCTAssertFalse(ProfileStore.deviceStartupRequested)
        let legacyStore = WKWebsiteDataStore(forIdentifier: try XCTUnwrap(UUID(uuidString: legacy.id)))
        try BrowserWindowController.prepareWebCrypto(on: legacyStore, persistent: true, profileID: legacy.id)
        XCTAssertNil(legacyStore.perform(NSSelectorFromString("_delegate"))?.takeUnretainedValue())
        // Corrupt active credential: fail closed, never provision a fresh key for that store.
        def.set(Data([0]), forKey: "ChatGPTSwiftWeb.DeviceSpace.v1")
        XCTAssertThrowsError(try ProfileStore.activateDeviceProtectedSpace())
        XCTAssertFalse(ProfileStore.deviceProfileInventoryReadable)
        XCTAssertThrowsError(try ProfileStore.deviceCredential(for: first.id))
        XCTAssertEqual(def.data(forKey: "ChatGPTSwiftWeb.DeviceSpace.v1"), Data([0]))
    }
}
