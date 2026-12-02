import AppKit
import Darwin
import Security
import WebKit

@main struct DeviceCryptoFixture {
    @MainActor static func main() async throws {
        guard #available(macOS 15.0, *), CommandLine.arguments.count == 4,
              let id = UUID(uuidString: CommandLine.arguments[3]),
              let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
              URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath() == URL(fileURLWithPath: home).resolvingSymlinksInPath() else { exit(2) }
        _ = NSApplication.shared
        // Process-local only. If a legacy authorization is required this test must fail, not prompt.
        guard SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else { exit(3) }
        let watchdog = Task { try await Task.sleep(nanoseconds: 20_000_000_000); exit(4) }
        defer { watchdog.cancel() }
        let mode = CommandLine.arguments[1], file = URL(fileURLWithPath: CommandLine.arguments[2])
        if mode == "write" { try JSONEncoder().encode(DeviceWebCryptoCredential.create()).write(to: file, options: .withoutOverwriting) }
        let credential = try JSONDecoder().decode(DeviceWebCryptoCredential.self, from: Data(contentsOf: file))
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore(forIdentifier: id)
        try DeviceWebCrypto.install(on: config.websiteDataStore, profileID: id, credential: credential)
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 320, height: 200), configuration: config)
        view.loadHTMLString("<body data-fixture='ready'></body>", baseURL: URL(string: "https://synthetic.invalid/"))
        var ready = false
        for _ in 0..<100 {
            if (try? await view.evaluateJavaScript("document.body?.dataset.fixture ?? ''")) as? String == "ready" { ready = true; break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard ready else { exit(5) }
        let result = try await view.callAsyncJavaScript("""
        const req=r=>new Promise((ok,no)=>{r.onsuccess=()=>ok(r.result);r.onerror=()=>no(r.error)});
        const opening=indexedDB.open('fixture',1);opening.onupgradeneeded=()=>opening.result.createObjectStore('items');const db=await req(opening);
        const present=!!await req(db.transaction('items').objectStore('items').getKey('record'));
        if (mode==='empty') { db.close(); return !present&&!document.cookie.includes('fixtureSession='); }
        const text='test-only '+space;
        if (mode==='write') {
          if (present) return false;
          const key=await crypto.subtle.generateKey({name:'AES-GCM',length:128},false,['encrypt','decrypt']);
          const iv=crypto.getRandomValues(new Uint8Array(12)); const ct=await crypto.subtle.encrypt({name:'AES-GCM',iv},key,new TextEncoder().encode(text));
          await new Promise((ok,no)=>{const t=db.transaction('items','readwrite');t.oncomplete=ok;t.onabort=()=>no(t.error);t.objectStore('items').add({key,ct,iv},'record')});
          document.cookie='fixtureSession='+space+'; Path=/; Secure; Max-Age=3600';
        }
        let data;try {data=await req(db.transaction('items').objectStore('items').get('record'));} catch(e) {db.close();return mode==='wrong-key'&&present;}
        db.close();if(mode==='wrong-key') return present&&(!data||!data.key);if (!data||data.key.extractable!==false) return false;
        const plain=await crypto.subtle.decrypt({name:'AES-GCM',iv:data.iv},data.key,data.ct);
        return new TextDecoder().decode(plain)===text && document.cookie.includes('fixtureSession='+space);
        """, arguments: ["mode":mode,"space":id.uuidString], in: nil, contentWorld: .page)
        guard result as? Bool == true else { exit(6) }
        #if BUILD_b
        print("Build B: \(mode) passed")
        #else
        print("Build A: \(mode) passed")
        #endif
    }
}
