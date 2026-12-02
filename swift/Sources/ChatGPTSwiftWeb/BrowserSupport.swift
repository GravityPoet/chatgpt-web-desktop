import AppKit
import ChatGPTSwiftWebCore
import Darwin
import Foundation
import OSLog
import Sparkle
import UniformTypeIdentifiers
import UserNotifications
import WebKit

struct CookieIdentity: Hashable {
    let name: String
    let domain: String
    let path: String

    init(_ cookie: HTTPCookie) {
        name = cookie.name
        domain = Self.normalizedDomain(cookie.domain)
        path = cookie.path
    }

    private static func normalizedDomain(_ domain: String) -> String {
        var normalized = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while normalized.hasPrefix(".") {
            normalized.removeFirst()
        }
        return normalized
    }
}

struct ExportedBrowserCookie: Codable {
    let domain: String
    let expirationDate: Double?
    let hostOnly: Bool?
    let httpOnly: Bool?
    let name: String
    let path: String
    let sameSite: String?
    let secure: Bool?
    let session: Bool?
    let value: String

    init(
        domain: String,
        expirationDate: Double?,
        hostOnly: Bool?,
        httpOnly: Bool?,
        name: String,
        path: String,
        sameSite: String?,
        secure: Bool?,
        session: Bool?,
        value: String
    ) {
        self.domain = domain
        self.expirationDate = expirationDate
        self.hostOnly = hostOnly
        self.httpOnly = httpOnly
        self.name = name
        self.path = path
        self.sameSite = sameSite
        self.secure = secure
        self.session = session
        self.value = value
    }

    init(cookie: HTTPCookie) {
        self.domain = cookie.domain
        self.name = cookie.name
        self.value = cookie.value
        self.path = cookie.path.isEmpty ? "/" : cookie.path
        self.secure = cookie.isSecure
        self.httpOnly = cookie.isHTTPOnly
        self.session = cookie.isSessionOnly
        self.hostOnly = !cookie.domain.hasPrefix(".")
        if cookie.isSessionOnly {
            self.expirationDate = nil
        } else {
            self.expirationDate = cookie.expiresDate?.timeIntervalSince1970
        }
        self.sameSite = Self.sameSiteString(from: cookie)
    }

    static func sameSiteString(from cookie: HTTPCookie) -> String? {
        if let raw = cookie.properties?[HTTPCookiePropertyKey("SameSite")] as? String {
            switch raw.lowercased() {
            case "lax":
                return "lax"
            case "strict":
                return "strict"
            case "none", "no_restriction":
                return "no_restriction"
            default:
                break
            }
        }
        if #available(macOS 10.15, *) {
            switch cookie.sameSitePolicy {
            case HTTPCookieStringPolicy.sameSiteLax:
                return "lax"
            case HTTPCookieStringPolicy.sameSiteStrict:
                return "strict"
            default:
                return nil
            }
        }
        return nil
    }

}

struct WebProfile: Codable {
    let id: String
    var name: String
    var createdAt: Date
    // Absent on legacy records. Never reinterpret an existing store with a new key.
    var deviceWebCrypto: DeviceWebCryptoCredential? = nil
}

enum WebsiteDataCleaner {
    static func removeAllData(from dataStore: WKWebsiteDataStore, completion: @escaping () -> Void) {
        let dataTypes = WKWebsiteDataStore.allWebsiteDataTypes()
        let group = DispatchGroup()

        group.enter()
        dataStore.removeData(ofTypes: dataTypes, modifiedSince: Date(timeIntervalSince1970: 0)) {
            group.leave()
        }

        group.enter()
        dataStore.httpCookieStore.getAllCookies { cookies in
            guard !cookies.isEmpty else {
                group.leave()
                return
            }

            let cookieGroup = DispatchGroup()
            for cookie in cookies {
                cookieGroup.enter()
                dataStore.httpCookieStore.delete(cookie) {
                    cookieGroup.leave()
                }
            }

            cookieGroup.notify(queue: .main) {
                group.leave()
            }
        }

        group.notify(queue: .main, execute: completion)
    }
}

struct ProfileExportDocument: Codable {
    let schemaVersion: Int
    let exportedAt: Date
    let sourceProfileID: String
    let name: String
    let homepage: String?
    let fingerprint: FingerprintProfile?
    let fingerprintDisabled: Bool?
    let enhancedPrivacyEnabled: Bool
}

struct FingerprintProfile: Codable {
    let presetID: String
    let displayName: String
    let userAgent: String
    let acceptLanguages: [String]
    let platform: String
    let hardwareConcurrency: Int
    let deviceMemory: Int
    let screenWidth: Int
    let screenHeight: Int
    let colorDepth: Int
    let devicePixelRatio: Double
    let maxTouchPoints: Int
    let timezone: String?

    /// Imported profile metadata is untrusted JSON. Keep the bounds tight enough that a profile
    /// cannot allocate an unexpectedly large user script or inject control characters into UI and
    /// WebKit configuration. The built-in catalogue intentionally stays well inside these limits.
    func isValidForImport() -> Bool {
        func validText(_ value: String, maximumLength: Int) -> Bool {
            !value.isEmpty
                && value.count <= maximumLength
                && !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        }

        guard validText(presetID, maximumLength: 128),
              validText(displayName, maximumLength: 256),
              validText(userAgent, maximumLength: 1024),
              validText(platform, maximumLength: 128),
              (1 ... 8).contains(acceptLanguages.count),
              acceptLanguages.allSatisfy({ validText($0, maximumLength: 32) }),
              (1 ... 128).contains(hardwareConcurrency),
              (1 ... 256).contains(deviceMemory),
              (320 ... 16_384).contains(screenWidth),
              (240 ... 16_384).contains(screenHeight),
              (1 ... 64).contains(colorDepth),
              devicePixelRatio.isFinite,
              (0.25 ... 8).contains(devicePixelRatio),
              (0 ... 32).contains(maxTouchPoints) else {
            return false
        }

        if let timezone {
            guard validText(timezone, maximumLength: 64), TimeZone(identifier: timezone) != nil else {
                return false
            }
        }
        return true
    }
}

/// Resolves the timezone of the current network egress for an explicitly selected fingerprint
/// preset. The native/default profile never consumes this cache, keeping its WebKit characteristics
/// unchanged. Every failure path degrades to nil, and refreshes only affect the next WebView.
enum GeoIPResolver {
    private static let cacheKey = "geoip.exit.timezone"

    private static var endpoints: [(url: URL, timezone: (Any) -> String?)] {
        var list: [(URL, (Any) -> String?)] = []
        if let u = URL(string: "https://ipwho.is/") {
            // ipwho.is: { "timezone": { "id": "America/New_York", ... } }
            list.append((u, { json in
                ((json as? [String: Any])?["timezone"] as? [String: Any])?["id"] as? String
            }))
        }
        if let u = URL(string: "https://ipinfo.io/json") {
            // ipinfo.io: { "timezone": "America/New_York", ... }
            list.append((u, { json in
                (json as? [String: Any])?["timezone"] as? String
            }))
        }
        return list
    }

    static func cachedTimezone() -> String? {
        guard let tz = UserDefaults.standard.string(forKey: cacheKey), isValidTimezone(tz) else {
            return nil
        }
        return tz
    }

    /// Resolve the exit timezone in the background; the completion runs on the main queue with the
    /// resolved timezone (nil on total failure) and whether it differs from the previously cached
    /// value, so a caller can refresh injection only when the exit actually changed.
    static func refresh(completion: ((String?, Bool) -> Void)? = nil) {
        let previous = cachedTimezone()
        DispatchQueue.global(qos: .utility).async {
            resolve(endpointIndex: 0) { resolved in
                if let resolved {
                    UserDefaults.standard.set(resolved, forKey: cacheKey)
                }
                guard let completion else { return }
                let changed = resolved != nil && resolved != previous
                DispatchQueue.main.async { completion(resolved, changed) }
            }
        }
    }

    private static func resolve(endpointIndex: Int, completion: @escaping (String?) -> Void) {
        let endpoints = self.endpoints
        guard endpointIndex < endpoints.count else {
            completion(nil)
            return
        }
        let endpoint = endpoints[endpointIndex]
        var request = URLRequest(url: endpoint.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpShouldHandleCookies = false
        request.setValue(nil, forHTTPHeaderField: "Cookie")

        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let session = URLSession(configuration: configuration)
        session.dataTask(with: request) { data, response, _ in
            defer { session.finishTasksAndInvalidate() }
            let validResponse: Bool
            if let httpResponse = response as? HTTPURLResponse,
               let responseURL = httpResponse.url,
               httpResponse.statusCode >= 200,
               httpResponse.statusCode < 300,
               responseURL.scheme?.lowercased() == "https",
               responseURL.host?.lowercased() == endpoint.url.host?.lowercased() {
                validResponse = true
            } else {
                validResponse = false
            }

            if validResponse,
               let data,
               data.count <= 128 * 1024,
               let json = try? JSONSerialization.jsonObject(with: data),
               let tz = endpoint.timezone(json), isValidTimezone(tz) {
                completion(tz)
            } else {
                resolve(endpointIndex: endpointIndex + 1, completion: completion)
            }
        }.resume()
    }

    private static func isValidTimezone(_ tz: String) -> Bool {
        !tz.isEmpty && tz.count <= 64 && TimeZone(identifier: tz) != nil
    }
}

enum SafariUserAgentPolicy {
    private static let safariBundlePath = "/Applications/Safari.app"
    private static let frozenSafariBuildToken = "605.1.15"

    static func normalizedVersion(_ rawVersion: String?) -> String? {
        guard let rawVersion else {
            return nil
        }
        let version = rawVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        let components = version.split(separator: ".", omittingEmptySubsequences: false)
        guard !version.isEmpty,
              version.count <= 24,
              (1 ... 4).contains(components.count),
              components.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) else {
            return nil
        }
        return version
    }

    static func applicationName(safariVersion: String?) -> String? {
        guard let version = normalizedVersion(safariVersion) else {
            return nil
        }
        return "Version/\(version) Safari/\(frozenSafariBuildToken)"
    }

    static func completeMacUserAgent(safariVersion: String?) -> String? {
        guard let applicationName = applicationName(safariVersion: safariVersion) else {
            return nil
        }
        return "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/\(frozenSafariBuildToken) (KHTML, like Gecko) \(applicationName)"
    }

    static var installedSafariVersion: String? {
        let bundle = Bundle(path: safariBundlePath)
        return normalizedVersion(bundle?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
    }

    static var currentApplicationName: String? {
        applicationName(safariVersion: installedSafariVersion)
    }

    static var currentCompleteMacUserAgent: String? {
        completeMacUserAgent(safariVersion: installedSafariVersion)
    }
}

enum FingerprintCatalog {
    static let offPresetID = "off"
    static let defaultAcceptLanguages = ["zh-CN", "en-US"]

    // Safari ships with macOS, so this uses the installed engine's product version. The fallback is
    // only for a damaged/missing Safari bundle and remains confined to an explicitly selected preset.
    private static let macSafariUserAgent = SafariUserAgentPolicy.currentCompleteMacUserAgent
        ?? "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko)"
    // iOS/iPadOS 26 freezes the UA OS token at 18_6 (like macOS freezes 10_15_7); the real OS major lives only in Version/ (26.0). Real devices report OS 18_6 — do NOT "correct" it to 26_0, that would be a detectable fake.
    private static let iPadSafari17UserAgent = "Mozilla/5.0 (iPad; CPU OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Mobile/15E148 Safari/604.1"
    private static let iPhoneSafari17UserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Mobile/15E148 Safari/604.1"

    static let presets: [FingerprintProfile] = [
        FingerprintProfile(
            presetID: "mba13",
            displayName: "MacBook Air 13\" M2",
            userAgent: macSafariUserAgent,
            acceptLanguages: defaultAcceptLanguages,
            platform: "MacIntel",
            hardwareConcurrency: 8,
            deviceMemory: 8,
            screenWidth: 1470,
            screenHeight: 956,
            colorDepth: 24,
            devicePixelRatio: 2.0,
            maxTouchPoints: 0,
            timezone: nil
        ),
        FingerprintProfile(
            presetID: "mbp14",
            displayName: "MacBook Pro 14\" M3",
            userAgent: macSafariUserAgent,
            acceptLanguages: defaultAcceptLanguages,
            platform: "MacIntel",
            hardwareConcurrency: 10,
            deviceMemory: 16,
            screenWidth: 1512,
            screenHeight: 982,
            colorDepth: 24,
            devicePixelRatio: 2.0,
            maxTouchPoints: 0,
            timezone: nil
        ),
        FingerprintProfile(
            presetID: "imac5k",
            displayName: "iMac 27\" 5K",
            userAgent: macSafariUserAgent,
            acceptLanguages: defaultAcceptLanguages,
            platform: "MacIntel",
            hardwareConcurrency: 10,
            deviceMemory: 32,
            screenWidth: 2560,
            screenHeight: 1440,
            colorDepth: 30,
            devicePixelRatio: 2.0,
            maxTouchPoints: 0,
            timezone: nil
        ),
        FingerprintProfile(
            presetID: "ipad13",
            displayName: "iPad Pro 12.9\"",
            userAgent: iPadSafari17UserAgent,
            acceptLanguages: defaultAcceptLanguages,
            platform: "iPad",
            hardwareConcurrency: 8,
            deviceMemory: 8,
            screenWidth: 1024,
            screenHeight: 1366,
            colorDepth: 24,
            devicePixelRatio: 2.0,
            maxTouchPoints: 10,
            timezone: nil
        ),
        FingerprintProfile(
            presetID: "iphone15pro",
            displayName: "iPhone 15 Pro",
            userAgent: iPhoneSafari17UserAgent,
            acceptLanguages: defaultAcceptLanguages,
            platform: "iPhone",
            hardwareConcurrency: 6,
            deviceMemory: 6,
            screenWidth: 393,
            screenHeight: 852,
            colorDepth: 24,
            devicePixelRatio: 3.0,
            maxTouchPoints: 5,
            timezone: nil
        ),
    ]

    static func preset(for id: String) -> FingerprintProfile? {
        presets.first { $0.presetID == id }
    }

    static func randomProfile() -> FingerprintProfile {
        randomMacProfile()
    }

    static func privacyAssessment(
        fingerprint: FingerprintProfile?,
        enhancedPrivacyEnabled: Bool,
        webRTCProtectionEnabled: Bool
    ) -> String {
        var lines: [String] = []
        if let fingerprint {
            lines.append("推荐基线：开启，当前空间固定为 \(fingerprint.displayName)")
            let issues = consistencyIssues(for: fingerprint)
            if issues.isEmpty {
                lines.append("Safari 一致性：通过基础检查")
            } else {
                lines.append("Safari 一致性：需注意 " + issues.joined(separator: "；"))
            }
        } else {
            lines.append("推荐基线：关闭，当前空间使用真实默认 Safari/WebKit 指纹")
        }
        lines.append("增强隐私：\(enhancedPrivacyEnabled ? "开启，Canvas/WebGL/Audio 等使用稳定扰动" : "关闭，JS 层高熵指纹暴露更多")")
        lines.append("WebRTC：\(webRTCProtectionEnabled ? "已屏蔽构造器和设备枚举" : "关闭，可能暴露本机网络和设备枚举")")
        lines.append("不可控残余：TLS/HTTP2/Worker/字体/GPU/IP/行为模式仍不能保证伪装成另一台真实设备")
        return lines.joined(separator: "\n")
    }

    private static func consistencyIssues(for fingerprint: FingerprintProfile) -> [String] {
        var issues: [String] = []
        let ua = fingerprint.userAgent
        let isSafariFamily = ua.contains("AppleWebKit")
            && ua.contains("Safari")
            && !ua.contains("Chrome")
            && !ua.contains("Firefox")
            && !ua.contains("Edg")
        if !isSafariFamily {
            issues.append("UA 不是 Safari/WebKit 家族")
        }
        if ua.contains("Macintosh") && fingerprint.platform != "MacIntel" {
            issues.append("Mac UA 与 platform 不一致")
        }
        if ua.contains("iPhone") && (fingerprint.platform != "iPhone" || fingerprint.maxTouchPoints == 0) {
            issues.append("iPhone UA 与触控/platform 不一致")
        }
        if ua.contains("iPad") && fingerprint.maxTouchPoints == 0 {
            issues.append("iPad UA 缺少触控能力")
        }
        if fingerprint.maxTouchPoints == 0 && (fingerprint.platform == "iPhone" || fingerprint.platform == "iPad") {
            issues.append("移动 platform 缺少触控能力")
        }
        if fingerprint.devicePixelRatio < 1.0 || fingerprint.devicePixelRatio > 3.0 {
            issues.append("DPR 超出常见 Safari 设备范围")
        }
        if fingerprint.screenWidth < 320 || fingerprint.screenHeight < 480 {
            issues.append("屏幕尺寸过小")
        }
        return issues
    }

    /// 指纹脚本使用的时区对齐片段。默认 Profile 不调用它，以保持原生 WebKit 特征稳定。
    private static func timezoneAlignmentBlock(timezone: String) -> String {
        return """
          try {
            const OrigDTF = Intl.DateTimeFormat;
            const TZ = \(jsonLiteral(timezone));
            function DateTimeFormat(locales, options) {
              const o = Object.assign({}, options || {});
              if (!o.timeZone) o.timeZone = TZ;
              return new OrigDTF(locales, o);
            }
            DateTimeFormat.prototype = OrigDTF.prototype;
            for (const k of ['supportedLocalesOf']) {
              if (typeof OrigDTF[k] === 'function') {
                DateTimeFormat[k] = OrigDTF[k].bind(OrigDTF);
                markFake(DateTimeFormat[k], k);
              }
            }
            markFake(DateTimeFormat, 'DateTimeFormat');
            Intl.DateTimeFormat = DateTimeFormat;
            const origResolved = Object.getOwnPropertyDescriptor(OrigDTF.prototype, 'resolvedOptions');
            if (origResolved && typeof origResolved.value === 'function') {
              const origFn = origResolved.value;
              function resolvedOptions() {
                const r = origFn.call(this);
                r.timeZone = TZ;
                return r;
              }
              markFake(resolvedOptions, 'resolvedOptions');
              Object.defineProperty(OrigDTF.prototype, 'resolvedOptions', { value: resolvedOptions, writable: true, configurable: true });
            }
            const origGetTZO = Date.prototype.getTimezoneOffset;
            function getTimezoneOffset() {
              try {
                const parts = new OrigDTF('en-US', { timeZone: TZ, timeZoneName: 'shortOffset' }).formatToParts(this);
                const tzPart = parts.find(p => p.type === 'timeZoneName');
                if (tzPart && tzPart.value) {
                  const m = tzPart.value.match(/GMT([+-])(\\d+)(?::(\\d+))?/);
                  if (m) {
                    const sign = m[1] === '+' ? -1 : 1;
                    const h = parseInt(m[2], 10) || 0;
                    const mi = parseInt(m[3] || '0', 10) || 0;
                    return sign * (h * 60 + mi);
                  }
                }
              } catch (_) {}
              return origGetTZO.call(this);
            }
            markFake(getTimezoneOffset, 'getTimezoneOffset');
            Date.prototype.getTimezoneOffset = getTimezoneOffset;
          } catch (_) {}
        """
    }

    static func script(for fingerprint: FingerprintProfile) -> String {
        let languagesJSON = jsonLiteral(fingerprint.acceptLanguages)
        let primaryLanguage = fingerprint.acceptLanguages.first ?? "en-US"
        // A selected preset's own timezone wins; otherwise fall back to the GeoIP-resolved exit
        // timezone so a VPN user's page timezone matches their exit IP's country (Cloudflare flags
        // IP/timezone mismatch). Nil on both -> no override -> system timezone, unchanged behavior.
        let resolvedTimezone = fingerprint.timezone ?? GeoIPResolver.cachedTimezone()
        let timezoneBlock = resolvedTimezone.map { timezoneAlignmentBlock(timezone: $0) } ?? ""

        return """
        (() => {
          if (window.__wkFingerprint) return;
          try {
            Object.defineProperty(window, '__wkFingerprint', { value: true, configurable: false, writable: false });
          } catch (_) {}

          const markFake = window.__wkMarkNative || ((fn) => fn);

          const defGetter = (obj, key, val, getterName) => {
            try {
              const fn = { [getterName]: function () { return val; } }[getterName];
              markFake(fn, getterName);
              Object.defineProperty(obj, key, { get: fn, configurable: true });
            } catch (_) {}
          };

          const langs = Object.freeze(\(languagesJSON).slice ? \(languagesJSON).slice() : \(languagesJSON));

          defGetter(Navigator.prototype, 'userAgent', \(jsonLiteral(fingerprint.userAgent)), 'get userAgent');
          defGetter(Navigator.prototype, 'vendor', 'Apple Computer, Inc.', 'get vendor');
          defGetter(Navigator.prototype, 'platform', \(jsonLiteral(fingerprint.platform)), 'get platform');
          defGetter(Navigator.prototype, 'language', \(jsonLiteral(primaryLanguage)), 'get language');
          defGetter(Navigator.prototype, 'languages', langs, 'get languages');
          defGetter(Navigator.prototype, 'hardwareConcurrency', \(fingerprint.hardwareConcurrency), 'get hardwareConcurrency');
          defGetter(Navigator.prototype, 'maxTouchPoints', \(fingerprint.maxTouchPoints), 'get maxTouchPoints');
          try {
            if ('webdriver' in navigator || 'webdriver' in Navigator.prototype) {
              defGetter(Navigator.prototype, 'webdriver', undefined, 'get webdriver');
            }
          } catch (_) {}
          try {
            if ('deviceMemory' in navigator || 'deviceMemory' in Navigator.prototype) {
              defGetter(Navigator.prototype, 'deviceMemory', undefined, 'get deviceMemory');
            }
          } catch (_) {}

          defGetter(Screen.prototype, 'width', \(fingerprint.screenWidth), 'get width');
          defGetter(Screen.prototype, 'height', \(fingerprint.screenHeight), 'get height');
          defGetter(Screen.prototype, 'availWidth', \(fingerprint.screenWidth), 'get availWidth');
          defGetter(Screen.prototype, 'availHeight', \(fingerprint.screenHeight), 'get availHeight');
          defGetter(Screen.prototype, 'colorDepth', \(fingerprint.colorDepth), 'get colorDepth');
          defGetter(Screen.prototype, 'pixelDepth', \(fingerprint.colorDepth), 'get pixelDepth');

          try {
            const dprFn = { 'get devicePixelRatio': function () { return \(fingerprint.devicePixelRatio); } }['get devicePixelRatio'];
            markFake(dprFn, 'get devicePixelRatio');
            Object.defineProperty(window, 'devicePixelRatio', { get: dprFn, configurable: true });
          } catch (_) {}

        \(timezoneBlock)
        })();
        """
    }

    static func enhancedPrivacyScript(profileID: String?, fingerprint: FingerprintProfile?) -> String {
        let seed = stableSeed(from: [profileID ?? "incognito", fingerprint?.presetID ?? "safari", "enhanced-privacy"].joined(separator: ":"))
        let maxTouchPoints = fingerprint?.maxTouchPoints ?? 0
        let orientationType: String
        if let fingerprint, fingerprint.screenHeight >= fingerprint.screenWidth {
            orientationType = "portrait-primary"
        } else {
            orientationType = "landscape-primary"
        }
        let orientationAngle = orientationType.hasPrefix("portrait") ? 0 : 90
        // Safari on Apple Silicon always reports "Apple GPU" regardless of touch
        let webGLRenderer = "Apple GPU"

        return """
        (() => {
          if (window.__wkEnhancedPrivacy) return;
          try {
            Object.defineProperty(window, '__wkEnhancedPrivacy', { value: true, configurable: false, writable: false });
          } catch (_) {}

          const seed = \(seed);
          const maxTouchPoints = \(maxTouchPoints);
          const markFake = window.__wkMarkNative || ((fn) => fn);

          const defGetter = (obj, key, val, getterName) => {
            try {
              const fn = { [getterName]: function () { return val; } }[getterName];
              markFake(fn, getterName);
              Object.defineProperty(obj, key, { get: fn, configurable: true });
            } catch (_) {}
          };
          const defValue = (obj, key, val) => {
            try { Object.defineProperty(obj, key, { value: val, configurable: true, writable: false }); } catch (_) {}
          };
          const wrap = (target, key, factory, fakeName) => {
            try {
              const original = target[key];
              if (typeof original !== 'function') return null;
              const replacement = factory(original);
              if (typeof replacement !== 'function') return null;
              markFake(replacement, fakeName || key);
              target[key] = replacement;
              return original;
            } catch (_) { return null; }
          };
          const noise = (i) => {
            let x = (seed + Math.imul(i + 1, 374761393)) | 0;
            x = Math.imul(x ^ (x >>> 13), 1274126177);
            return ((x ^ (x >>> 16)) & 1) ? 1 : -1;
          };

          try {
            if ('userAgentData' in navigator || 'userAgentData' in Navigator.prototype) {
              defGetter(Navigator.prototype, 'userAgentData', undefined, 'get userAgentData');
            }
          } catch (_) {}
          try {
            if ('connection' in navigator || 'connection' in Navigator.prototype) {
              defGetter(Navigator.prototype, 'connection', undefined, 'get connection');
            }
          } catch (_) {}

          if (maxTouchPoints > 0) {
            try {
              if (!('ontouchstart' in window)) defGetter(window, 'ontouchstart', null, 'get ontouchstart');
              if (!window.TouchEvent && window.UIEvent) defValue(window, 'TouchEvent', window.UIEvent);
            } catch (_) {}
            try {
              const origMatchMedia = window.matchMedia;
              if (typeof origMatchMedia === 'function') {
                const touchOverrides = [
                  { re: /\\(\\s*hover\\s*:\\s*hover\\s*\\)/i, value: false },
                  { re: /\\(\\s*hover\\s*:\\s*none\\s*\\)/i, value: true },
                  { re: /\\(\\s*any-hover\\s*:\\s*hover\\s*\\)/i, value: false },
                  { re: /\\(\\s*any-hover\\s*:\\s*none\\s*\\)/i, value: true },
                  { re: /\\(\\s*pointer\\s*:\\s*fine\\s*\\)/i, value: false },
                  { re: /\\(\\s*pointer\\s*:\\s*coarse\\s*\\)/i, value: true },
                  { re: /\\(\\s*pointer\\s*:\\s*none\\s*\\)/i, value: false },
                  { re: /\\(\\s*any-pointer\\s*:\\s*fine\\s*\\)/i, value: false },
                  { re: /\\(\\s*any-pointer\\s*:\\s*coarse\\s*\\)/i, value: true }
                ];
                const mediaOverrideCache = new Map();
                function matchMedia(query) {
                  const result = origMatchMedia.call(this, query);
                  try {
                    const q = String(query || '');
                    if (!/(hover|pointer)/i.test(q)) return result;
                    let override = mediaOverrideCache.get(q);
                    if (override === undefined) {
                      override = null;
                      for (const rule of touchOverrides) {
                        if (rule.re.test(q)) {
                          override = rule.value;
                          break;
                        }
                      }
                      mediaOverrideCache.set(q, override);
                    }
                    if (override === null) return result;
                    return Object.assign({}, result, {
                      matches: override,
                      media: q,
                      onchange: null,
                      addEventListener: result.addEventListener ? result.addEventListener.bind(result) : function () {},
                      removeEventListener: result.removeEventListener ? result.removeEventListener.bind(result) : function () {},
                      addListener: result.addListener ? result.addListener.bind(result) : function () {},
                      removeListener: result.removeListener ? result.removeListener.bind(result) : function () {},
                      dispatchEvent: result.dispatchEvent ? result.dispatchEvent.bind(result) : function () { return true; }
                    });
                  } catch (_) {}
                  return result;
                }
                markFake(matchMedia, 'matchMedia');
                window.matchMedia = matchMedia;
              }
            } catch (_) {}
          }

          const orientation = Object.freeze({
            type: \(jsonLiteral(orientationType)),
            angle: \(orientationAngle),
            onchange: null,
            addEventListener: function () {},
            removeEventListener: function () {},
            dispatchEvent: function () { return true; }
          });
          markFake(orientation.addEventListener, 'addEventListener');
          markFake(orientation.removeEventListener, 'removeEventListener');
          markFake(orientation.dispatchEvent, 'dispatchEvent');
          defGetter(Screen.prototype, 'orientation', orientation, 'get orientation');

          try {
            if (navigator.permissions && navigator.permissions.query) {
              const originalQuery = navigator.permissions.query.bind(navigator.permissions);
              function query(descriptor) {
                try {
                  return originalQuery(descriptor).catch(function () { return Promise.resolve({ state: 'prompt', onchange: null }); });
                } catch (_) {
                  return Promise.resolve({ state: 'prompt', onchange: null });
                }
              }
              markFake(query, 'query');
              navigator.permissions.query = query;
            }
          } catch (_) {}

          try {
            if (!navigator.mediaDevices) {
              const emptyEnumerate = function enumerateDevices() { return Promise.resolve([]); };
              markFake(emptyEnumerate, 'enumerateDevices');
              defGetter(Navigator.prototype, 'mediaDevices', { enumerateDevices: emptyEnumerate }, 'get mediaDevices');
            } else if (navigator.mediaDevices.enumerateDevices) {
              const originalEnumerateDevices = navigator.mediaDevices.enumerateDevices.bind(navigator.mediaDevices);
              const wrappedEnumerate = function enumerateDevices() {
                return originalEnumerateDevices().catch(function () { return []; });
              };
              markFake(wrappedEnumerate, 'enumerateDevices');
              navigator.mediaDevices.enumerateDevices = wrappedEnumerate;
            }
          } catch (_) {}

          const maxNoiseWrites = 4096;
          const boundedNoiseStep = (length, minimum) => Math.max(minimum, Math.ceil((length || 0) / maxNoiseWrites));
          const applyCanvasNoise = (imageData, offset) => {
            try {
              const data = imageData && imageData.data;
              if (!data) return imageData;
              const step = boundedNoiseStep(data.length, 251);
              for (let i = offset || 0; i < data.length; i += step) {
                data[i] = Math.max(0, Math.min(255, data[i] + noise(i)));
              }
            } catch (_) {}
            return imageData;
          };
          const perturbCanvas = (canvas) => {
            try {
              if (!canvas || !canvas.width || !canvas.height) return;
              const ctx = canvas.getContext('2d', { willReadFrequently: true });
              if (!ctx) return;
              const width = Math.min(4, canvas.width);
              const height = Math.min(4, canvas.height);
              const imageData = ctx.getImageData(0, 0, width, height);
              applyCanvasNoise(imageData, 3);
              ctx.putImageData(imageData, 0, 0);
            } catch (_) {}
          };
          try {
            const canvas2D = window.CanvasRenderingContext2D && CanvasRenderingContext2D.prototype;
            if (canvas2D) {
              wrap(canvas2D, 'getImageData', function (original) {
                return function getImageData() {
                  return applyCanvasNoise(original.apply(this, arguments), 7);
                };
              }, 'getImageData');
            }
            if (window.HTMLCanvasElement) {
              wrap(HTMLCanvasElement.prototype, 'toDataURL', function (original) {
                return function toDataURL() {
                  perturbCanvas(this);
                  return original.apply(this, arguments);
                };
              }, 'toDataURL');
              wrap(HTMLCanvasElement.prototype, 'toBlob', function (original) {
                return function toBlob() {
                  perturbCanvas(this);
                  return original.apply(this, arguments);
                };
              }, 'toBlob');
            }
          } catch (_) {}

          const patchWebGL = (proto) => {
            if (!proto) return;
            wrap(proto, 'getParameter', function (original) {
              return function getParameter(parameter) {
                if (parameter === 37445) return 'Apple Inc.';
                if (parameter === 37446) return \(jsonLiteral(webGLRenderer));
                return original.apply(this, arguments);
              };
            }, 'getParameter');
            wrap(proto, 'readPixels', function (original) {
              return function readPixels() {
                const result = original.apply(this, arguments);
                try {
                  const pixels = arguments[6];
                  if (pixels && typeof pixels.length === 'number') {
                    const step = boundedNoiseStep(pixels.length, 257);
                    for (let i = 0; i < pixels.length; i += step) {
                      pixels[i] = Math.max(0, Math.min(255, pixels[i] + noise(i + 11)));
                    }
                  }
                } catch (_) {}
                return result;
              };
            }, 'readPixels');
          };
          patchWebGL(window.WebGLRenderingContext && WebGLRenderingContext.prototype);
          patchWebGL(window.WebGL2RenderingContext && WebGL2RenderingContext.prototype);

          try {
            if (window.AudioBuffer && AudioBuffer.prototype.getChannelData) {
              wrap(AudioBuffer.prototype, 'getChannelData', function (original) {
                return function getChannelData() {
                  const data = original.apply(this, arguments);
                  try {
                    const step = boundedNoiseStep(data.length, 293);
                    for (let i = 0; i < data.length; i += step) {
                      data[i] += noise(i + 23) * 0.0000001;
                    }
                  } catch (_) {}
                  return data;
                };
              }, 'getChannelData');
            }
            if (window.AnalyserNode && AnalyserNode.prototype.getFloatFrequencyData) {
              wrap(AnalyserNode.prototype, 'getFloatFrequencyData', function (original) {
                return function getFloatFrequencyData(array) {
                  const result = original.apply(this, arguments);
                  try {
                    const step = boundedNoiseStep(array.length, 307);
                    for (let i = 0; i < array.length; i += step) {
                      array[i] += noise(i + 31) * 0.0001;
                    }
                  } catch (_) {}
                  return result;
                };
              }, 'getFloatFrequencyData');
            }
          } catch (_) {}
        })();
        """
    }

    private static func randomMacProfile() -> FingerprintProfile {
        let cores = [4, 6, 8, 10, 12].randomElement() ?? 8
        let memory = [8, 16, 32].randomElement() ?? 16
        let screen = [
            (1470, 956),
            (1512, 982),
            (1920, 1080),
            (2560, 1440),
            (3024, 1964),
        ].randomElement() ?? (1470, 956)

        return FingerprintProfile(
            presetID: "random-\(UUID().uuidString)",
            displayName: "随机：Mac Safari 稳定指纹",
            userAgent: macSafariUserAgent,
            acceptLanguages: defaultAcceptLanguages,
            platform: "MacIntel",
            hardwareConcurrency: cores,
            deviceMemory: memory,
            screenWidth: screen.0,
            screenHeight: screen.1,
            colorDepth: 24,
            devicePixelRatio: 2.0,
            maxTouchPoints: 0,
            timezone: nil
        )
    }

    private static func randomIpadProfile() -> FingerprintProfile {
        let cores = [6, 8].randomElement() ?? 8
        let memory = [6, 8].randomElement() ?? 8
        let screen = [
            (820, 1180),
            (834, 1194),
            (1024, 1366),
        ].randomElement() ?? (1024, 1366)

        return FingerprintProfile(
            presetID: "random-\(UUID().uuidString)",
            displayName: "随机：iPad-ish",
            userAgent: iPadSafari17UserAgent,
            acceptLanguages: defaultAcceptLanguages,
            platform: "iPad",
            hardwareConcurrency: cores,
            deviceMemory: memory,
            screenWidth: screen.0,
            screenHeight: screen.1,
            colorDepth: 24,
            devicePixelRatio: 2.0,
            maxTouchPoints: 10,
            timezone: nil
        )
    }

    private static func randomIphoneProfile() -> FingerprintProfile {
        let cores = [4, 6].randomElement() ?? 6
        let memory = [4, 6, 8].randomElement() ?? 6
        let screen = [
            (390, 844),
            (393, 852),
            (430, 932),
        ].randomElement() ?? (393, 852)

        return FingerprintProfile(
            presetID: "random-\(UUID().uuidString)",
            displayName: "随机：iPhone-ish",
            userAgent: iPhoneSafari17UserAgent,
            acceptLanguages: defaultAcceptLanguages,
            platform: "iPhone",
            hardwareConcurrency: cores,
            deviceMemory: memory,
            screenWidth: screen.0,
            screenHeight: screen.1,
            colorDepth: 24,
            devicePixelRatio: 3.0,
            maxTouchPoints: 5,
            timezone: nil
        )
    }

    private static func jsonLiteral<T: Encodable>(_ value: T) -> String {
        guard let data = try? JSONEncoder().encode(value),
              let string = String(data: data, encoding: .utf8) else {
            return "null"
        }
        return string
    }

    private static func stableSeed(from value: String) -> UInt32 {
        var hash: UInt32 = 2166136261
        for byte in value.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16777619
        }
        return hash == 0 ? 1 : hash
    }
}

enum ProfileStore {
    // The legacy profile list and selected IDs must stay readable by an older binary
    // without making it select the protected store on installer rollback.
    private static let deviceProfileKey = "ChatGPTSwiftWeb.DeviceSpace.v1"
    private static let deviceCurrentKey = deviceProfileKey + ".Current"
    private static let deviceStartupKey = deviceProfileKey + ".Startup"

    static var hasProtectedCatalog: Bool {
        let defaults = UserDefaults.standard
        return defaults.object(forKey: ProtectedSpaceCatalog.key) != nil || defaults.bool(forKey: ProtectedSpaceCatalog.enrolledKey)
    }

    static var deviceStartupRequested: Bool { hasProtectedCatalog || UserDefaults.standard.bool(forKey: deviceStartupKey) }

    private static func deviceProfile() throws -> WebProfile? {
        guard let raw = UserDefaults.standard.object(forKey: deviceProfileKey) else { return nil }
        guard let data = raw as? Data, data.count <= 16_384,
              let profile = try? JSONDecoder().decode(WebProfile.self, from: data),
              profile.id != defaultProfileID, profile.deviceWebCrypto != nil,
              isValidProfileMetadata([profile]) else { throw DeviceWebCryptoError.unavailable }
        return profile
    }

    static var deviceProfileInventoryReadable: Bool {
        do { _ = try ProtectedSpaceCatalog.read(); _ = try deviceProfile(); return true } catch { return false }
    }

    static func deviceCredential(for id: String) throws -> DeviceWebCryptoCredential? {
        if let catalog = try ProtectedSpaceCatalog.read() {
            guard let key = catalog.profiles.first(where: { $0.id == id })?.deviceWebCrypto else { throw DeviceWebCryptoError.unavailable }
            return key
        }
        guard let profile = try deviceProfile(), profile.id == id else { return nil }
        return profile.deviceWebCrypto
    }

    static func legacyProfilesForCleanup() throws -> [WebProfile] {
        guard !metadataRecoveryRequired, pendingDataMutation == nil, deviceProfileInventoryReadable else { throw DeviceWebCryptoError.unavailable }
        guard let raw = UserDefaults.standard.object(forKey: profilesDefaultsKey) else { return [] }
        guard let data = raw as? Data, data.count <= maximumProfileMetadataBytes,
              let records = try? JSONDecoder().decode([WebProfile].self, from: data),
              isValidProfileMetadata(records), records.allSatisfy({ $0.deviceWebCrypto == nil }) else { throw DeviceWebCryptoError.unavailable }
        var protectedIDs = Set(try ProtectedSpaceCatalog.read()?.profiles.map(\.id) ?? [])
        if let original = try deviceProfile() { protectedIDs.insert(original.id) }
        guard protectedIDs.isDisjoint(with: records.map(\.id)) else { throw DeviceWebCryptoError.unavailable }
        return records
    }

    @MainActor static func forgetRetiredProfile(id: String) throws {
        guard let catalog = try ProtectedSpaceCatalog.read(), !catalog.profiles.contains(where: { $0.id == id }) else { throw DeviceWebCryptoError.unavailable }
        let records = try legacyProfilesForCleanup()
        guard records.contains(where: { $0.id == id }) else { throw DeviceWebCryptoError.unavailable }
        let remaining = try JSONEncoder().encode(records.filter { $0.id != id })
        ProfileSessionStore.clear(profileID: id)
        removeAllMetadata(for: id)
        DownloadCenter.shared.forget(profileID: id) // ledger only, not the downloaded files
        let defaults = UserDefaults.standard
        for key in [currentProfileDefaultsKey, startupProfileDefaultsKey] where defaults.string(forKey: key) == id { defaults.removeObject(forKey: key) }
        defaults.set(remaining, forKey: profilesDefaultsKey)
        guard defaults.data(forKey: profilesDefaultsKey) == remaining else { throw DeviceWebCryptoError.unavailable }
    }
    private static let corruptProfilesBackupKey = profilesDefaultsKey + ".CorruptBackup"
    private static let metadataRecoveryRequiredKey = profilesDefaultsKey + ".RecoveryRequired"
    private static let pendingDataMutationKey = profilesDefaultsKey + ".PendingDataMutation"
    private static let maximumProfileMetadataBytes = 1 * 1024 * 1024
    private static let maximumProfileCount = 128

    static var metadataRecoveryRequired: Bool {
        UserDefaults.standard.bool(forKey: metadataRecoveryRequiredKey)
    }

    static var corruptProfilesBackupData: Data? {
        UserDefaults.standard.data(forKey: corruptProfilesBackupKey)
    }

    static func markPendingDataMutation(kind: String, profileID: String) {
        UserDefaults.standard.set(
            ["kind": kind, "profileID": profileID],
            forKey: pendingDataMutationKey
        )
    }

    static var pendingDataMutation: (kind: String, profileID: String)? {
        guard let value = UserDefaults.standard.dictionary(forKey: pendingDataMutationKey),
              let kind = value["kind"] as? String,
              let profileID = value["profileID"] as? String,
              !kind.isEmpty,
              !profileID.isEmpty else {
            return nil
        }
        return (kind, profileID)
    }

    static func clearPendingDataMutation() {
        UserDefaults.standard.removeObject(forKey: pendingDataMutationKey)
    }

    static func restoreProfilesFromBackup() -> Bool {
        guard let data = corruptProfilesBackupData,
              data.count <= maximumProfileMetadataBytes,
              let profiles = try? JSONDecoder().decode([WebProfile].self, from: data),
              isValidProfileMetadata(profiles) else {
            return false
        }
        UserDefaults.standard.set(data, forKey: profilesDefaultsKey)
        UserDefaults.standard.removeObject(forKey: metadataRecoveryRequiredKey)
        _ = loadProfiles()
        return !metadataRecoveryRequired
    }

    static func resetToDefaultAfterRecovery() {
        let profiles = [WebProfile(id: defaultProfileID, name: "默认", createdAt: Date())]
        if let data = try? JSONEncoder().encode(profiles) {
            UserDefaults.standard.set(data, forKey: profilesDefaultsKey)
        }
        UserDefaults.standard.removeObject(forKey: currentProfileDefaultsKey)
        UserDefaults.standard.removeObject(forKey: startupProfileDefaultsKey)
        UserDefaults.standard.removeObject(forKey: metadataRecoveryRequiredKey)
    }

    static func ensurePrivacyBaseline() {
        let profiles = loadProfiles()
        for profile in profiles {
            ensureFingerprintBaseline(for: profile.id)
            let enhancedKey = profileEnhancedPrivacyDefaultsPrefix + profile.id
            if UserDefaults.standard.object(forKey: enhancedKey) == nil {
                UserDefaults.standard.set(false, forKey: enhancedKey)
            }
        }
    }

    private static func ensureFingerprintBaseline(for profileID: String) {
        let fingerprintKey = profileFingerprintDefaultsPrefix + profileID
        let disabledKey = profileFingerprintDisabledDefaultsPrefix + profileID
        guard UserDefaults.standard.data(forKey: fingerprintKey) == nil,
              UserDefaults.standard.object(forKey: disabledKey) == nil else {
            return
        }
        disableFingerprint(for: profileID)
    }

    static func loadProfiles() -> [WebProfile] {
        if hasProtectedCatalog { return (try? ProtectedSpaceCatalog.read()?.profiles) ?? [] }
        var profiles: [WebProfile]
        if let data = UserDefaults.standard.data(forKey: profilesDefaultsKey) {
            guard data.count <= maximumProfileMetadataBytes else {
                if UserDefaults.standard.data(forKey: corruptProfilesBackupKey) == nil {
                    UserDefaults.standard.set(data, forKey: corruptProfilesBackupKey)
                }
                UserDefaults.standard.set(true, forKey: metadataRecoveryRequiredKey)
                return [WebProfile(id: defaultProfileID, name: "默认", createdAt: Date(timeIntervalSince1970: 0))]
            }
            guard let decoded = try? JSONDecoder().decode([WebProfile].self, from: data) else {
                if UserDefaults.standard.data(forKey: corruptProfilesBackupKey) == nil {
                    UserDefaults.standard.set(data, forKey: corruptProfilesBackupKey)
                }
                UserDefaults.standard.set(true, forKey: metadataRecoveryRequiredKey)
                return [WebProfile(id: defaultProfileID, name: "默认", createdAt: Date(timeIntervalSince1970: 0))]
            }
            profiles = decoded
        } else {
            profiles = []
        }

        guard isValidProfileMetadata(profiles) else {
            if let data = UserDefaults.standard.data(forKey: profilesDefaultsKey),
               UserDefaults.standard.data(forKey: corruptProfilesBackupKey) == nil {
                UserDefaults.standard.set(data, forKey: corruptProfilesBackupKey)
            }
            UserDefaults.standard.set(true, forKey: metadataRecoveryRequiredKey)
            return [WebProfile(id: defaultProfileID, name: "默认", createdAt: Date(timeIntervalSince1970: 0))]
        }

        // A user or recovery tool may have restored a valid metadata blob after a previous
        // corruption event. Keep the preserved backup, but reopen normal profile mutations once
        // the current blob is valid again.
        UserDefaults.standard.removeObject(forKey: metadataRecoveryRequiredKey)

        if !profiles.contains(where: { $0.id == defaultProfileID }) {
            profiles.insert(WebProfile(id: defaultProfileID, name: "默认", createdAt: Date()), at: 0)
            save(profiles)
        }
        if let device = try? deviceProfile(), !profiles.contains(where: { $0.id == device.id }) { profiles.append(device) }
        return profiles
    }

    private static func isValidProfileMetadata(_ profiles: [WebProfile]) -> Bool {
        guard profiles.count <= maximumProfileCount else {
            return false
        }
        var ids = Set<String>()
        for profile in profiles {
            guard !profile.id.isEmpty,
                  isCanonicalProfileID(profile.id),
                  !profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  profile.name.count <= 256,
                  !profile.name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                  ids.insert(profile.id).inserted else {
                return false
            }
        }
        return profiles.filter { $0.id == defaultProfileID }.count <= 1
    }

    private static func isCanonicalProfileID(_ id: String) -> Bool {
        guard id != defaultProfileID else {
            return true
        }
        guard let uuid = UUID(uuidString: id) else {
            return false
        }
        // UUID strings are used as WKWebsiteDataStore identifiers and as UserDefaults key
        // suffixes. Reject case variants so two metadata records cannot address the same store.
        return uuid.uuidString == id
    }

    static func startupProfileID() -> String {
        if hasProtectedCatalog { return (try? ProtectedSpaceCatalog.read()?.startupID) ?? defaultProfileID }
        let profiles = loadProfiles()
        if metadataRecoveryRequired {
            return defaultProfileID
        }
        if deviceStartupRequested, let device = try? deviceProfile() { return device.id }
        if let stored = UserDefaults.standard.string(forKey: startupProfileDefaultsKey),
           profiles.contains(where: { $0.id == stored }),
           stored == defaultProfileID || UUID(uuidString: stored) != nil,
           stored == defaultProfileID || isProfileIsolationAvailable {
            return stored
        }
        UserDefaults.standard.removeObject(forKey: startupProfileDefaultsKey)
        return defaultProfileID
    }

    @discardableResult
    static func setStartupProfileID(_ id: String) -> Bool {
        if hasProtectedCatalog {
            guard var catalog = try? ProtectedSpaceCatalog.read(), catalog.profiles.contains(where: { $0.id == id }) else { return false }
            catalog.startupID = id
            do { try catalog.write(); return true } catch { return false }
        }
        var profiles = loadProfiles()
        guard !metadataRecoveryRequired else {
            return false
        }
        guard let idx = profiles.firstIndex(where: { $0.id == id }),
              id == defaultProfileID || UUID(uuidString: id) != nil,
              id == defaultProfileID || isProfileIsolationAvailable else {
            return false
        }
        if profiles[idx].deviceWebCrypto != nil {
            UserDefaults.standard.set(true, forKey: deviceStartupKey)
            return true
        }
        let profile = profiles.remove(at: idx)
        profiles.insert(profile, at: 0)
        save(profiles)
        UserDefaults.standard.set(id, forKey: startupProfileDefaultsKey)
        UserDefaults.standard.removeObject(forKey: deviceStartupKey)
        return true
    }

    static func clearStartupProfileIfNeeded(_ id: String) {
        guard UserDefaults.standard.string(forKey: startupProfileDefaultsKey) == id else {
            return
        }
        UserDefaults.standard.removeObject(forKey: startupProfileDefaultsKey)
    }

    static func applyStartupProfileIfAvailable() {
        guard UserDefaults.standard.string(forKey: startupProfileDefaultsKey) != nil else {
            return
        }
        setCurrentProfileID(startupProfileID())
    }

    @MainActor
    static func selectStartupProfile(requestDeviceSpace: Bool) throws {
        if #available(macOS 15.0, *) {
            var catalog = try ensureProtectedCatalog()
            let selected = requestDeviceSpace ? catalog.profiles[0].id : catalog.startupID
            if catalog.currentID != selected || catalog.startupID != selected {
                catalog.currentID = selected; catalog.startupID = selected; try catalog.write()
            }
            return
        }
        guard !requestDeviceSpace, !deviceStartupRequested else { throw DeviceWebCryptoError.unavailable }
        applyStartupProfileIfAvailable()
    }

    static func save(_ profiles: [WebProfile]) {
        // Rollback/old-system registry only. Never replace a protected registry
        // with a stale list of display records.
        guard !hasProtectedCatalog, !metadataRecoveryRequired else {
            return
        }
        if let profile = profiles.first(where: { $0.deviceWebCrypto != nil }),
           let existing = try? deviceProfile(), existing.id == profile.id, existing.name != profile.name,
           let updated = try? JSONEncoder().encode(profile) {
            UserDefaults.standard.set(updated, forKey: deviceProfileKey)
        }
        guard let data = try? JSONEncoder().encode(profiles.filter { $0.deviceWebCrypto == nil }) else {
            return
        }
        UserDefaults.standard.set(data, forKey: profilesDefaultsKey)
    }

    static func rename(id: String, to name: String) throws -> WebProfile {
        guard ProtectedSpaceCatalog.validName(name) else { throw DeviceWebCryptoError.unavailable }
        if var catalog = try ProtectedSpaceCatalog.read() {
            guard let i = catalog.profiles.firstIndex(where: { $0.id == id }),
                  !catalog.profiles.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { throw DeviceWebCryptoError.unavailable }
            catalog.profiles[i].name = name
            try catalog.write()
            return catalog.profiles[i]
        }
        var records = loadProfiles()
        guard !metadataRecoveryRequired, let i = records.firstIndex(where: { $0.id == id }) else { throw DeviceWebCryptoError.unavailable }
        records[i].name = name; save(records)
        guard let result = loadProfiles().first(where: { $0.id == id && $0.name == name }) else { throw DeviceWebCryptoError.unavailable }
        return result
    }

    /// Adopt the existing special v1 space byte-for-byte, never a legacy WebKit key.
    /// Keep v1/legacy preferences as independent rollback inputs; don't expose v2 stores to older builds.
    @available(macOS 15.0, *)
    @MainActor
    private static func ensureProtectedCatalog() throws -> ProtectedSpaceCatalog {
        guard !metadataRecoveryRequired, pendingDataMutation == nil else { throw DeviceWebCryptoError.unavailable }
        if let catalog = try ProtectedSpaceCatalog.read() { return catalog }
        let legacy = try legacyProfilesForCleanup()
        let selected: WebProfile
        if let existing = try deviceProfile() {
            selected = existing
        } else {
            guard !deviceStartupRequested, !UserDefaults.standard.bool(forKey: deviceCurrentKey) else {
                throw DeviceWebCryptoError.unavailable
            }
            selected = try ProtectedSpaceCatalog.provision(named: "默认空间", excluding: Set(legacy.map(\.id)))
        }
        guard let id = UUID(uuidString: selected.id), let credential = selected.deviceWebCrypto else { throw DeviceWebCryptoError.unavailable }
        try DeviceWebCrypto.install(on: WKWebsiteDataStore(forIdentifier: id), profileID: id, credential: credential)
        let catalog = ProtectedSpaceCatalog(profiles: [selected], currentID: selected.id, startupID: selected.id)
        try catalog.write()
        return catalog
    }

    enum NewSpaceSettings { case blank, clone(String), imported(ProfileExportDocument) }

    @MainActor
    static func createProtectedProfile(named name: String, settings: NewSpaceSettings = .blank) throws -> WebProfile {
        guard #available(macOS 15.0, *) else { throw DeviceWebCryptoError.unavailable }
        var catalog = try ensureProtectedCatalog()
        // The source supplies preferences only, never a destination UUID, credential or store.
        let homepage: URL?, fingerprint: FingerprintProfile?, enhancedPrivacy: Bool
        switch settings {
        case .blank: (homepage, fingerprint, enhancedPrivacy) = (nil, nil, false)
        case .clone(let source):
            guard catalog.profiles.contains(where: { $0.id == source }) else { throw DeviceWebCryptoError.unavailable }
            (homepage, fingerprint, enhancedPrivacy) = (homepageString(for: source).flatMap(URL.init(string:)), nil, isEnhancedPrivacyEnabled(for: source))
        case .imported(let document):
            homepage = document.homepage.flatMap { NavigationRules.validatedExternalURL($0) }
            fingerprint = document.fingerprintDisabled == true ? nil : document.fingerprint
            enhancedPrivacy = document.enhancedPrivacyEnabled
        }
        let profile = try catalog.add(named: name, legacyIDs: Set(try legacyProfilesForCleanup().map(\.id)))
        try catalog.write()
        setHomepage(homepage, for: profile.id)
        if let fingerprint { setFingerprint(fingerprint, for: profile.id) } else { disableFingerprint(for: profile.id) }
        setEnhancedPrivacyEnabled(enhancedPrivacy, for: profile.id)
        return profile
    }

    static var fallbackProfileID: String {
        (try? ProtectedSpaceCatalog.read()?.profiles.first?.id) ?? defaultProfileID
    }

    static func forgetDeviceProfileAfterDeletion(id: String) throws {
        if var catalog = try ProtectedSpaceCatalog.read() {
            try catalog.forget(id); try catalog.write()
        } else if let record = try deviceProfile(), record.id == id {
            for key in [deviceProfileKey, deviceStartupKey, deviceCurrentKey] { UserDefaults.standard.removeObject(forKey: key) }
        }
    }

    static func resetDefaultProfile() {
        var profiles = loadProfiles()
        profiles.removeAll { $0.id == defaultProfileID }
        profiles.insert(WebProfile(id: defaultProfileID, name: "默认", createdAt: Date()), at: 0)
        save(profiles)
        removeHomepage(for: defaultProfileID)
        disableFingerprint(for: defaultProfileID)
        setEnhancedPrivacyEnabled(false, for: defaultProfileID)
        clearStartupProfileIfNeeded(defaultProfileID)
    }

    static func currentProfileID() -> String {
        if hasProtectedCatalog { return (try? ProtectedSpaceCatalog.read()?.currentID) ?? defaultProfileID }
        let stored = UserDefaults.standard.string(forKey: currentProfileDefaultsKey) ?? defaultProfileID
        let profiles = loadProfiles()
        if metadataRecoveryRequired {
            return defaultProfileID
        }
        if UserDefaults.standard.bool(forKey: deviceCurrentKey), let device = try? deviceProfile() { return device.id }
        guard profiles.contains(where: { $0.id == stored }),
              stored == defaultProfileID || UUID(uuidString: stored) != nil,
              stored == defaultProfileID || isProfileIsolationAvailable else {
            UserDefaults.standard.set(defaultProfileID, forKey: currentProfileDefaultsKey)
            return defaultProfileID
        }
        return stored
    }

    @discardableResult
    static func setCurrentProfileID(_ id: String) -> Bool {
        if hasProtectedCatalog {
            guard var catalog = try? ProtectedSpaceCatalog.read(), catalog.profiles.contains(where: { $0.id == id }) else { return false }
            catalog.currentID = id
            do { try catalog.write(); return true } catch { return false }
        }
        let profiles = loadProfiles()
        guard !metadataRecoveryRequired else {
            return false
        }
        if profiles.contains(where: { $0.id == id && $0.deviceWebCrypto != nil }) {
            UserDefaults.standard.set(true, forKey: deviceCurrentKey)
            return true
        }
        UserDefaults.standard.removeObject(forKey: deviceCurrentKey)
        guard profiles.contains(where: { $0.id == id }),
              id == defaultProfileID || UUID(uuidString: id) != nil,
              id == defaultProfileID || isProfileIsolationAvailable else {
            UserDefaults.standard.set(defaultProfileID, forKey: currentProfileDefaultsKey)
            return false
        }
        UserDefaults.standard.set(id, forKey: currentProfileDefaultsKey)
        return true
    }

    static func currentProfile() -> WebProfile {
        let profiles = loadProfiles()
        let id = currentProfileID()
        // UI may ask for a label while storage is in recovery. No persistent WebView
        // is allowed to open with this placeholder when the protected catalog is unreadable.
        return profiles.first(where: { $0.id == id }) ?? profiles.first ?? WebProfile(id: defaultProfileID, name: "空间不可用", createdAt: .distantPast)
    }

    static func homepageURL(for profileID: String) -> URL {
        let key = profileHomepageDefaultsPrefix + profileID
        if let raw = UserDefaults.standard.string(forKey: key),
           let url = NavigationRules.validatedExternalURL(raw) {
            return url
        }
        return chatGPTURL
    }

    static func homepageString(for profileID: String) -> String? {
        guard let raw = UserDefaults.standard.string(forKey: profileHomepageDefaultsPrefix + profileID),
              let validated = NavigationRules.validatedExternalURL(raw) else {
            return nil
        }
        return validated.absoluteString
    }

    static func setHomepage(_ url: URL?, for profileID: String) {
        let key = profileHomepageDefaultsPrefix + profileID
        if let url, let validated = NavigationRules.validatedExternalURL(url.absoluteString) {
            UserDefaults.standard.set(validated.absoluteString, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    static func removeHomepage(for profileID: String) {
        UserDefaults.standard.removeObject(forKey: profileHomepageDefaultsPrefix + profileID)
    }

    static func isEnhancedPrivacyEnabled(for profileID: String?) -> Bool {
        guard let profileID else {
            return false
        }
        return UserDefaults.standard.bool(forKey: profileEnhancedPrivacyDefaultsPrefix + profileID)
    }

    static func setEnhancedPrivacyEnabled(_ enabled: Bool, for profileID: String) {
        let key = profileEnhancedPrivacyDefaultsPrefix + profileID
        UserDefaults.standard.set(enabled, forKey: key)
    }

    static func removeAllMetadata(for profileID: String) {
        removeHomepage(for: profileID)
        setFingerprint(nil, for: profileID)
        UserDefaults.standard.removeObject(forKey: profileEnhancedPrivacyDefaultsPrefix + profileID)
        PromptDraftStore.clearDraft(for: profileID)
    }

    private static var isProfileIsolationAvailable: Bool {
        if #available(macOS 14.0, *) {
            return true
        }
        return false
    }

    static func fingerprint(for profileID: String?) -> FingerprintProfile? {
        guard let profileID else {
            return nil
        }
        guard !isFingerprintDisabled(for: profileID) else {
            return nil
        }
        let key = profileFingerprintDefaultsPrefix + profileID
        guard let data = UserDefaults.standard.data(forKey: key),
              let fingerprint = try? JSONDecoder().decode(FingerprintProfile.self, from: data),
              fingerprint.isValidForImport() else {
            return nil
        }
        return fingerprint
    }

    static func isFingerprintDisabled(for profileID: String) -> Bool {
        UserDefaults.standard.bool(forKey: profileFingerprintDisabledDefaultsPrefix + profileID)
    }

    static func setFingerprint(_ fingerprint: FingerprintProfile?, for profileID: String) {
        let key = profileFingerprintDefaultsPrefix + profileID
        let disabledKey = profileFingerprintDisabledDefaultsPrefix + profileID
        guard let fingerprint else {
            UserDefaults.standard.removeObject(forKey: key)
            UserDefaults.standard.removeObject(forKey: disabledKey)
            return
        }
        guard fingerprint.isValidForImport() else {
            return
        }
        guard let data = try? JSONEncoder().encode(fingerprint) else {
            return
        }
        UserDefaults.standard.set(data, forKey: key)
        UserDefaults.standard.removeObject(forKey: disabledKey)
    }

    static func disableFingerprint(for profileID: String) {
        UserDefaults.standard.removeObject(forKey: profileFingerprintDefaultsPrefix + profileID)
        UserDefaults.standard.set(true, forKey: profileFingerprintDisabledDefaultsPrefix + profileID)
    }
}

enum PrivacySettings {
    static func isWebRTCProtectionRequested() -> Bool {
        if UserDefaults.standard.object(forKey: webRTCProtectionDefaultsKey) == nil {
            return false
        }
        return UserDefaults.standard.bool(forKey: webRTCProtectionDefaultsKey)
    }

    static func isWebRTCProtectionEnabled() -> Bool {
        isWebRTCProtectionRequested()
    }

    static func setWebRTCProtectionEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: webRTCProtectionDefaultsKey)
    }

    static func keepThirdPartyLinksInApp() -> Bool {
        if UserDefaults.standard.object(forKey: keepThirdPartyLinksInAppDefaultsKey) == nil {
            return NavigationRules.defaultKeepThirdPartyLinksInApp
        }
        return UserDefaults.standard.bool(forKey: keepThirdPartyLinksInAppDefaultsKey)
    }

    static func setKeepThirdPartyLinksInApp(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: keepThirdPartyLinksInAppDefaultsKey)
    }
}

let webRTCBlockerScript = """
(() => {
  if (window.__wkRTCGuard) return;
        try {
          Object.defineProperty(window, '__wkRTCGuard', { value: true, configurable: false, writable: false });
        } catch (_) {}
        try {
          const markFake = window.__wkMarkNative || ((fn) => fn);
          const names = ['RTCPeerConnection', 'webkitRTCPeerConnection', 'mozRTCPeerConnection', 'RTCIceCandidate', 'RTCSessionDescription', 'RTCDataChannel'];
          for (const name of names) {
            try {
              Object.defineProperty(window, name, { value: undefined, configurable: false, writable: false });
            } catch (_) {}
          }
          if (navigator.mediaDevices && navigator.mediaDevices.enumerateDevices) {
            const original = navigator.mediaDevices.enumerateDevices.bind(navigator.mediaDevices);
            const enumerateDevices = function enumerateDevices() { return original().then(() => []); };
            markFake(enumerateDevices, 'enumerateDevices');
            navigator.mediaDevices.enumerateDevices = enumerateDevices;
          }
        } catch (_) {}
      })();
"""

let privacySignalsScript = """
(() => {
  if (window.__wkPrivacySignals) return;
  try {
    Object.defineProperty(window, '__wkPrivacySignals', { value: true, configurable: false, writable: false });
  } catch (_) {}

  const markFake = window.__wkMarkNative || ((fn) => fn);
  const defineBooleanGetter = (target, key, value) => {
    try {
      const getterName = 'get ' + key;
      const fn = { [getterName]: function () { return value; } }[getterName];
      markFake(fn, getterName);
      Object.defineProperty(target, key, { get: fn, configurable: true });
    } catch (_) {}
  };

  defineBooleanGetter(Navigator.prototype, 'globalPrivacyControl', true);
  defineBooleanGetter(navigator, 'globalPrivacyControl', true);
})();
"""

let openAIPasskeyFallbackScript = """
(() => {
  if (window.__wkOpenAIPasskeyFallbackInstalled) return;

  const trustedHost = (host) => {
    const normalized = String(host || '').toLowerCase();
    return normalized === 'chatgpt.com'
      || normalized.endsWith('.chatgpt.com')
      || normalized === 'chat.openai.com'
      || normalized.endsWith('.chat.openai.com')
      || normalized === 'openai.com'
      || normalized.endsWith('.openai.com');
  };

  const authLikePage = () => {
    const host = String(location.hostname || '').toLowerCase();
    const path = String(location.pathname || '').toLowerCase();
    return host === 'auth.openai.com'
      || host === 'auth0.openai.com'
      || host.startsWith('auth.')
      || path.includes('/auth')
      || path.includes('/login')
      || path.includes('/signin')
      || path.includes('/sign-in')
      || path.includes('/credential')
      || path.includes('/passkey')
      || path.includes('/webauthn');
  };

  if (!trustedHost(location.hostname) || !authLikePage() || location.pathname.startsWith('/cdn-cgi/')) return;

  try {
    Object.defineProperty(window, '__wkOpenAIPasskeyFallbackInstalled', { value: true, configurable: false, writable: false });
    Object.defineProperty(window, '__wkOpenAIPasskeyFallbackActive', { value: true, configurable: false, writable: false });
  } catch (_) {}

  const signalFallback = (reason) => {
    try {
      if (!window.__wkOpenAIPasskeyFallbackUsed) {
        Object.defineProperty(window, '__wkOpenAIPasskeyFallbackUsed', { value: true, configurable: true, writable: false });
      }
      window.__wkOpenAIPasskeyFallbackReason = String(reason || 'passkey');
      window.dispatchEvent(new CustomEvent('chatgpt-swift-passkey-fallback', { detail: { reason: window.__wkOpenAIPasskeyFallbackReason } }));
    } catch (_) {}
  };

  const unsupportedError = () => {
    try {
      return new DOMException('Passkey is unavailable in this local WKWebView wrapper. Use another sign-in method.', 'NotAllowedError');
    } catch (_) {
      const error = new Error('Passkey is unavailable in this local WKWebView wrapper. Use another sign-in method.');
      error.name = 'NotAllowedError';
      return error;
    }
  };

  try {
    Reflect.deleteProperty(window, 'PublicKeyCredential');
  } catch (_) {}

  try {
    if ('PublicKeyCredential' in window) {
      Object.defineProperty(window, 'PublicKeyCredential', {
        get: function () {
          signalFallback('PublicKeyCredential');
          return undefined;
        },
        configurable: true
      });
    }
  } catch (_) {}

  try {
    const credentials = navigator.credentials;
    if (!credentials) return;

    const originalGet = typeof credentials.get === 'function' ? credentials.get.bind(credentials) : null;
    const originalCreate = typeof credentials.create === 'function' ? credentials.create.bind(credentials) : null;

    const hasPublicKeyRequest = (options) => {
      try {
        return !!options && typeof options === 'object' && 'publicKey' in options;
      } catch (_) {
        return false;
      }
    };

    const get = function get(options) {
      if (hasPublicKeyRequest(options)) {
        signalFallback('navigator.credentials.get(publicKey)');
        return Promise.reject(unsupportedError());
      }
      return originalGet ? originalGet(options) : Promise.reject(unsupportedError());
    };

    const create = function create(options) {
      if (hasPublicKeyRequest(options)) {
        signalFallback('navigator.credentials.create(publicKey)');
        return Promise.reject(unsupportedError());
      }
      return originalCreate ? originalCreate(options) : Promise.reject(unsupportedError());
    };

    try {
      Object.defineProperty(credentials, 'get', { value: get, configurable: true, writable: true });
    } catch (_) {
      try { credentials.get = get; } catch (_) {}
    }
    try {
      Object.defineProperty(credentials, 'create', { value: create, configurable: true, writable: true });
    } catch (_) {
      try { credentials.create = create; } catch (_) {}
    }
  } catch (_) {}
})();
"""

let passkeyLimitationNoticeScript = """
(() => {
  if (window.__wkPasskeyLimitationNoticeInstalled) return;
  try {
    Object.defineProperty(window, '__wkPasskeyLimitationNoticeInstalled', { value: true, configurable: false, writable: false });
  } catch (_) {}

  const trustedHost = (host) => {
    const normalized = String(host || '').toLowerCase();
    return normalized === 'chatgpt.com'
      || normalized.endsWith('.chatgpt.com')
      || normalized === 'chat.openai.com'
      || normalized.endsWith('.chat.openai.com')
      || normalized === 'openai.com'
      || normalized.endsWith('.openai.com');
  };

  const fallbackActive = () => !!window.__wkOpenAIPasskeyFallbackActive;
  const fallbackUsed = () => !!window.__wkOpenAIPasskeyFallbackUsed;
  const pageLooksLikeCloudflareChallenge = () => {
    if (location.pathname.startsWith('/cdn-cgi/challenge-platform/')) return true;
    return !!document.querySelector([
      'iframe[src*="challenges.cloudflare.com"]',
      '.cf-turnstile',
      '#cf-challenge-running',
      '#challenge-stage',
      '[data-cf-challenge]'
    ].join(','));
  };
  const authLikePage = () => {
    const host = String(location.hostname || '').toLowerCase();
    const path = String(location.pathname || '').toLowerCase();
    return host === 'auth.openai.com'
      || host === 'auth0.openai.com'
      || host.startsWith('auth.')
      || path.includes('/auth')
      || path.includes('/login')
      || path.includes('/signin')
      || path.includes('/sign-in')
      || path.includes('/credential')
      || path.includes('/passkey')
      || path.includes('/webauthn');
  };

  if (!trustedHost(location.hostname) || !authLikePage() || pageLooksLikeCloudflareChallenge()) return;

  const pageLooksLikePasskey = () => {
    const href = String(location.href || '').toLowerCase();
    const text = String(document.body ? document.body.innerText || '' : '').toLowerCase();
    const urlSignal = href.includes('passkey')
      || href.includes('webauthn')
      || href.includes('security_key')
      || href.includes('publickeycredential')
      || href.includes('credential');
    const textSignal = text.includes('使用密钥继续')
      || text.includes('通行密钥')
      || text.includes('帐户的密钥')
      || text.includes('账户的密钥')
      || text.includes('passkey to continue')
      || text.includes('continue with passkey')
      || text.includes('use your passkey')
      || text.includes('we found a passkey')
      || text.includes('security key to continue')
      || text.includes('use your security key');
    return urlSignal || textSignal;
  };

  const pageLooksLikeAuthFallback = () => {
    const href = String(location.href || '').toLowerCase();
    return fallbackActive() && (
      fallbackUsed()
      || href.includes('auth')
      || href.includes('login')
      || href.includes('signin')
      || href.includes('verify')
      || href.includes('verification')
      || href.includes('continue')
      || href.includes('credential')
      || href.includes('passkey')
      || href.includes('webauthn')
    );
  };

  const showNotice = () => {
    if (pageLooksLikeCloudflareChallenge()) return;
    if (!trustedHost(location.hostname) || (!pageLooksLikePasskey() && !pageLooksLikeAuthFallback())) return;
    if (document.getElementById('chatgpt-swift-passkey-notice')) return;
    if (!document.body || window.__wkPasskeyLimitationNoticeDismissed) return;

    const notice = document.createElement('aside');
    notice.id = 'chatgpt-swift-passkey-notice';
    notice.setAttribute('role', 'status');
    notice.style.cssText = [
      'position:fixed',
      'top:18px',
      'left:50%',
      'transform:translateX(-50%)',
      'z-index:2147483647',
      'box-sizing:border-box',
      'width:min(760px,calc(100vw - 32px))',
      'padding:14px 44px 14px 16px',
      'border:1px solid rgba(255,255,255,.16)',
      'border-radius:10px',
      'background:rgba(17,17,17,.96)',
      'color:#fff',
      'box-shadow:0 14px 40px rgba(0,0,0,.22)',
      'font:14px/1.45 -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif',
      'text-align:left'
    ].join(';');

    const title = document.createElement('div');
    title.textContent = fallbackActive()
      ? (fallbackUsed() ? '已阻止这个页面调用 passkey / WebAuthn。' : '已为这个本地 WKWebView 关闭 passkey / WebAuthn。')
      : '这个本地 WKWebView wrapper 不能使用 chatgpt.com / openai.com 的 Apple 通行密钥。';
    title.style.cssText = 'font-weight:650;margin:0 0 4px';
    notice.appendChild(title);

    const detail = document.createElement('div');
    detail.textContent = fallbackActive()
      ? '请继续使用邮箱验证码、密码或“尝试其他方法”。如必须用通行密钥，请改用 Safari、Chrome 或官方 ChatGPT App。'
      : '请点“尝试其他方法”，或用 Safari、Chrome、官方 ChatGPT App 完成 passkey 登录。';
    detail.style.cssText = 'color:rgba(255,255,255,.78);margin:0';
    notice.appendChild(detail);

    const close = document.createElement('button');
    close.type = 'button';
    close.setAttribute('aria-label', '关闭提示');
    close.textContent = '×';
    close.style.cssText = [
      'position:absolute',
      'top:8px',
      'right:10px',
      'width:28px',
      'height:28px',
      'border:0',
      'border-radius:999px',
      'background:rgba(255,255,255,.12)',
      'color:#fff',
      'font:20px/26px -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif',
      'cursor:pointer'
    ].join(';');
    close.addEventListener('click', () => {
      window.__wkPasskeyLimitationNoticeDismissed = true;
      notice.remove();
    });
    notice.appendChild(close);

    document.body.appendChild(notice);
  };

  const schedule = () => window.requestAnimationFrame(showNotice);
  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', schedule, { once: true });
  } else {
    schedule();
  }
  window.addEventListener('chatgpt-swift-passkey-fallback', schedule);
  window.setTimeout(schedule, 1000);
  window.setTimeout(schedule, 3000);

  try {
    const observer = new MutationObserver(schedule);
    observer.observe(document.documentElement, { childList: true, subtree: true });
    window.setTimeout(() => observer.disconnect(), 15000);
  } catch (_) {}
})();
"""

// Recover only the archive modal that remains visible after its own close handler has settled.
// Leave the site's DOM and history alone; native WebKit reloads the parent when recovery is needed.
let chatDialogDismissalRecoveryScript = #"""
(() => {
  const host = location.hostname.toLowerCase();
  if (window !== window.top || location.protocol !== 'https:' ||
      (location.port && location.port !== '443') ||
      !(host === 'chatgpt.com' || host.endsWith('.chatgpt.com') ||
        host === 'chat.openai.com' || host.endsWith('.chat.openai.com'))) return;
  if (window.__chatgptSwiftArchiveDismissal) return;
  const challenge = () => location.pathname.startsWith('/cdn-cgi/') ||
    !!document.querySelector('iframe[src*="challenges.cloudflare.com"],.cf-turnstile,#cf-challenge-running,#challenge-stage,[data-cf-challenge]');
  if (challenge()) return;
  const dialogSelector = '[role="dialog"],[aria-modal="true"]';
  const visible = element => {
    if (!element.isConnected || element.closest('[hidden],[inert],[aria-hidden="true"]')) return false;
    const rect = element.getBoundingClientRect(), style = getComputedStyle(element);
    return rect.width > 0 && rect.height > 0 && style.display !== 'none' && style.visibility !== 'hidden';
  };
  const archiveDialog = () => {
    if (!['#settings/DataControls/ArchivedChats','#settings/DataControls'].includes(location.hash) || challenge()) return null;
    const dialogs = Array.from(document.querySelectorAll(dialogSelector)).filter(visible);
    const dialog = dialogs[dialogs.length - 1];
    const heading = dialog?.querySelector('h1,h2,h3,[role="heading"]');
    return /^(已归档的聊天|已归档对话|archived chats?|archived conversations?)$/i.test((heading?.textContent || '').trim()) ? dialog : null;
  };
  let timer = 0, pendingURL = null;
  const needsRecovery = () => pendingURL === location.href && !!archiveDialog();
  window.__chatgptSwiftArchiveDismissal = { needsRecovery };
  const schedule = () => {
    clearTimeout(timer);
    const page = location.origin + location.pathname + location.search;
    timer = setTimeout(() => {
      timer = 0;
      if (page !== location.origin + location.pathname + location.search || !archiveDialog()) return;
      pendingURL = location.href;
      try {
        window.webkit.messageHandlers.dialogDismissal.postMessage({action:'archivedClose',url:pendingURL});
      } catch (_) {}
    }, 420);
  };
  window.addEventListener('pagehide', () => {clearTimeout(timer);pendingURL=null;});
  document.addEventListener('click', event => {
    if ((typeof event.button === 'number' && event.button !== 0) || event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return;
    const dialog = archiveDialog();
    const button = event.target instanceof Element ? event.target.closest('button') : null;
    if (!dialog || !button || button.disabled || !visible(button) || button.closest(dialogSelector) !== dialog) return;
    const label = button.getAttribute('aria-label') || button.getAttribute('title') || button.textContent || '';
    if (/^(关闭|close|dismiss)$/i.test(label.trim())) schedule();
  }, true);
  document.addEventListener('keydown', event => {
    if (event.key === 'Escape' && !event.isComposing && !event.repeat &&
        !event.altKey && !event.ctrlKey && !event.metaKey && !event.shiftKey && archiveDialog()) schedule();
  }, true);
})();
"""#

// WebKit can leave ChatGPT's ProseMirror editor and its flex/grid wrappers at the
// one-line height after a long input. Keep the repair local to the visible editor,
// grow it to a bounded multiline surface, and let the editor itself scroll past the cap.
let composerLayoutFixScript = #"""
(() => {
  const host = location.hostname.toLowerCase();
  if (window !== window.top || location.protocol !== 'https:' ||
      (location.port && location.port !== '443') ||
      !(host === 'chatgpt.com' || host.endsWith('.chatgpt.com') ||
        host === 'chat.openai.com' || host.endsWith('.chat.openai.com'))) return;
  if (window.__chatgptSwiftComposerLayout) return;
  const blocked = () => location.pathname.startsWith('/cdn-cgi/') ||
    !!document.querySelector('iframe[src*="challenges.cloudflare.com"],.cf-turnstile,#cf-challenge-running,#challenge-stage,[data-cf-challenge]');
  const selector = '#prompt-textarea,textarea[data-testid="prompt-textarea"],[contenteditable="true"][data-testid="prompt-textarea"],[role="textbox"][contenteditable="true"]';
  const controlSelector = '#composer-plus-btn,button[data-testid="composer-plus-btn"],button[data-testid="send-button"],button[aria-label*="添加"],button[aria-label*="模型"],button[aria-label*="听写"],button[aria-label*="发送"],button[aria-label*="Send"],button[aria-label*="Dictate"]';
  const ensureScrollbarStyle = () => {
    if (document.getElementById('chatgpt-swift-composer-scrollbar-style')) return;
    const style = document.createElement('style');
    style.id = 'chatgpt-swift-composer-scrollbar-style';
    style.textContent = `
      [data-chatgpt-swift-composer-paint] { position-visibility:always !important; -webkit-mask-image:none !important; mask-image:none !important; }
      [data-chatgpt-swift-composer-box] { height:auto !important; min-height:0 !important; max-height:none !important; overflow:visible !important; }
      [data-chatgpt-swift-composer-layout="active"] {
        box-sizing:border-box !important; height:auto !important; min-height:26px !important;
        max-height:min(220px, 46vh) !important; min-width:0 !important; max-width:100% !important;
        white-space:pre-wrap !important; overflow-wrap:anywhere !important; overflow-x:hidden !important; overflow-y:auto !important;
      }
      textarea[data-chatgpt-swift-composer-layout="active"] { height:var(--chatgpt-swift-textarea-height, auto) !important; }
      [data-chatgpt-swift-scrollbar-host] { position:relative !important; }
      [data-chatgpt-swift-composer-layout="active"]::-webkit-scrollbar {
        width: 14px !important;
        height: 14px !important;
      }
      [data-chatgpt-swift-composer-layout="active"]::-webkit-scrollbar-track {
        background: transparent !important;
        border-radius: 999px !important;
      }
      [data-chatgpt-swift-composer-layout="active"]::-webkit-scrollbar-thumb {
        min-height: 42px !important;
        background: rgba(0,0,0,.42) !important;
        border: 2px solid transparent !important;
        border-radius: 999px !important;
        background-clip: content-box !important;
      }
      [data-chatgpt-swift-composer-layout="active"]::-webkit-scrollbar-thumb:hover {
        background: rgba(0,0,0,.58) !important;
        background-clip: content-box !important;
      }
      #chatgpt-swift-composer-scrollbar {
        position: absolute !important;
        top: 12px !important;
        right: 8px !important;
        bottom: 52px !important;
        width: 10px !important;
        z-index: 2147483000 !important;
        border-radius: 999px !important;
        background: transparent !important;
        pointer-events: none !important;
      }
      #chatgpt-swift-composer-scrollbar > div {
        width: 10px !important;
        min-height: 36px !important;
        border-radius: 999px !important;
        background: rgba(0,0,0,.34) !important;
      }
      #chatgpt-swift-composer-scrollbar[hidden] {
        display: none !important;
      }
    `;
    (document.head || document.documentElement).appendChild(style);
  };
  const maximumHeight = 220;
  const visible = el => {
    if (!el?.isConnected || el.closest('[hidden],[inert],[aria-hidden="true"],[data-state="closed"]')) return false;
    const rect = el.getBoundingClientRect(), style = getComputedStyle(el);
    return rect.width > 1 && rect.height > 1 && style.display !== 'none' && style.visibility !== 'hidden' && style.opacity !== '0';
  };
  const textOf = el => el instanceof HTMLTextAreaElement ? el.value : el.textContent || '';
  const findEditor = () => {
    const primary = document.getElementById('prompt-textarea');
    return visible(primary) ? primary : Array.from(document.querySelectorAll(selector)).find(visible);
  };
  const isWorkEditor = editor => /(?:工作|work)/i.test(String(editor?.getAttribute('aria-label') || ''));
  let activeEditor = null, activeChain = [], scheduled = 0, activeShell = null, activeScrollbar = null;
  let textareaValue = null, textareaWidth = 0, revealAfterInput = false;
  const removeScrollbar = () => {
    activeEditor?.removeEventListener('scroll', updateScrollbar);
    activeScrollbar?.remove();
    activeShell?.removeAttribute('data-chatgpt-swift-scrollbar-host');
    activeScrollbar = null;
    activeShell = null;
  };
  const releaseLayout = () => {
    removeScrollbar();
    activeEditor?.removeAttribute('data-chatgpt-swift-composer-layout');
    activeEditor?.style.removeProperty('--chatgpt-swift-textarea-height');
    for (const parent of activeChain) parent.removeAttribute('data-chatgpt-swift-composer-box');
    textareaValue = null;
  };
  // Stop at the actual composer, not a fixed number of React wrappers. Never
  // set a height or overflow on the conversation scroller, main, body or html.
  const chainFor = editor => {
    const chain = [editor];
    for (let p = editor.parentElement; p && !p.matches('main,[role="main"],article,body,html'); p = p.parentElement) {
      if (p.querySelector('main,article,[data-message-author-role]')) break;
      chain.push(p);
      if (p.matches('form,fieldset') || p.querySelector(controlSelector)) break;
    }
    return chain;
  };
  const needsLayout = (editor, chain) => {
    const r = editor.getBoundingClientRect();
    const cap = Math.min(maximumHeight, innerHeight * .46);
    if (editor.scrollHeight > editor.clientHeight + 1 && (editor.clientHeight < cap - 1 || !/auto|scroll/.test(getComputedStyle(editor).overflowY))) return true;
    if (editor instanceof HTMLTextAreaElement) {
      return chain.some(n => {
        if (n === editor || getComputedStyle(n).display === 'contents') return false;
        const style = getComputedStyle(n), box = n.getBoundingClientRect();
        return /hidden|clip/.test(`${style.overflow} ${style.overflowY}`) && n.clientHeight < editor.offsetHeight - 1 && box.height > 0;
      });
    }
    const range = document.createRange(); range.selectNodeContents(editor);
    const ink = range.getBoundingClientRect();
    return chain.some(n => {
      const s = getComputedStyle(n);
      if (s.display === 'contents' || !/hidden|clip|auto|scroll/.test(s.overflowY)) return false;
      const box = n === editor ? r : n.getBoundingClientRect();
      if (n.clientHeight >= cap - 1 && /auto|scroll/.test(s.overflowY)) return false;
      return ink.bottom > box.bottom + 1 || ink.top < box.top - 1;
    });
  };
  const updateScrollbar = () => {
    if (!activeScrollbar || !activeEditor || !activeShell) return;
    const thumb = activeScrollbar.firstElementChild;
    const scrollRange = activeEditor.scrollHeight - activeEditor.clientHeight;
    activeScrollbar.hidden = scrollRange <= 0;
    const trackHeight = activeScrollbar.clientHeight;
    if (!thumb || trackHeight <= 0 || scrollRange <= 0) return;
    const thumbHeight = Math.min(trackHeight, Math.max(36, Math.round(trackHeight * activeEditor.clientHeight / activeEditor.scrollHeight)));
    const travel = Math.max(0, trackHeight - thumbHeight);
    const top = Math.round(travel * activeEditor.scrollTop / scrollRange);
    thumb.style.height = `${thumbHeight}px`;
    thumb.style.transform = `translateY(${top}px)`;
  };
  const ensureScrollbar = (editor, shell) => {
    if (!shell || getComputedStyle(shell).display === 'contents') return;
    if (activeScrollbar && activeShell !== shell) removeScrollbar();
    activeShell = shell;
    if (!activeScrollbar) {
      if (getComputedStyle(shell).position === 'static') shell.setAttribute('data-chatgpt-swift-scrollbar-host','');
      const track = document.createElement('div');
      track.id = 'chatgpt-swift-composer-scrollbar';
      track.setAttribute('role', 'presentation');
      track.setAttribute('aria-hidden','true');
      track.appendChild(document.createElement('div'));
      shell.appendChild(track);
      activeScrollbar = track;
    }
    editor.addEventListener('scroll', updateScrollbar, { passive: true });
    updateScrollbar();
  };
  const detach = () => {
    releaseLayout();
    for (const n of activeChain) n.removeAttribute('data-chatgpt-swift-composer-paint');
    resize.disconnect(); activeEditor = null; activeChain = [];
  };
  const sync = () => { if (!scheduled) scheduled = setTimeout(layout, 0); };
  const layout = () => {
    scheduled = 0;
    const reveal = revealAfterInput; revealAfterInput = false;
    const editor = !blocked() && findEditor();
    if (!editor || isWorkEditor(editor)) { if (activeEditor) detach(); return; }
    const chain = chainFor(editor);
    if (editor !== activeEditor || chain.length !== activeChain.length || chain.some((n,i) => n !== activeChain[i])) {
      detach(); activeEditor = editor; activeChain = chain;
      ensureScrollbarStyle();
      for (const n of chain) {
        if (getComputedStyle(n).display === 'contents') continue;
        n.setAttribute('data-chatgpt-swift-composer-paint',''); resize.observe(n);
      }
    }
    const repaired = editor.hasAttribute('data-chatgpt-swift-composer-layout');
    const text = textOf(editor);
    // A placeholder paragraph (often <p><br></p>) isn't a draft. Multiple
    // empty paragraphs, however, are real Shift+Enter input and need the space.
    if (!text.replace(/[\s\u200B\uFEFF]/g,'') && !text.includes('\n') && editor.querySelectorAll('br').length < 2) {
      if (repaired) releaseLayout(); return;
    }
    if (!repaired && !needsLayout(editor, chain)) return;
    if (!repaired) {
      editor.setAttribute('data-chatgpt-swift-composer-layout','active');
      for (const n of chain.slice(1)) {
        if (getComputedStyle(n).display !== 'contents') n.setAttribute('data-chatgpt-swift-composer-box','');
      }
    }
    if (editor instanceof HTMLTextAreaElement && (textareaValue !== text || textareaWidth !== editor.clientWidth)) {
      const top = editor.scrollTop;
      editor.style.setProperty('--chatgpt-swift-textarea-height','0px');
      const borders = editor.offsetHeight - editor.clientHeight;
      editor.style.setProperty('--chatgpt-swift-textarea-height', (editor.scrollHeight + borders) + 'px');
      editor.scrollTop = top;
      textareaValue = text; textareaWidth = editor.clientWidth;
    }
    const scrollable = editor.scrollHeight > editor.clientHeight + 1;
    if (scrollable) {
      const shell = chain.slice(1).reverse().find(n => getComputedStyle(n).display !== 'contents');
      ensureScrollbar(editor, shell);
      // Reveal only the insertion point, never move focus/selection or scroll
      // the transcript to the bottom when editing earlier lines or resizing.
      const s = window.getSelection();
      if (reveal && document.activeElement === editor && s?.isCollapsed && s.rangeCount && editor.contains(s.focusNode)) {
        const caret = s.getRangeAt(0).getBoundingClientRect(), box = editor.getBoundingClientRect();
        if (caret.height && caret.bottom > box.bottom) editor.scrollTop += caret.bottom - box.bottom;
        else if (caret.height && caret.top < box.top) editor.scrollTop += caret.top - box.top;
      }
    } else if (activeScrollbar) removeScrollbar();
  };
  const resize = new ResizeObserver(sync);
  const observer = new MutationObserver(records => {
    if (!activeEditor?.isConnected || records.some(r => activeEditor.contains(r.target) || activeChain.includes(r.target) ||
        Array.from(r.addedNodes).some(n => n.nodeType === 1 && (n.matches(selector) || n.querySelector(selector))))) sync();
  });
  observer.observe(document.documentElement, {childList:true, subtree:true, characterData:true, attributes:true, attributeFilter:['style','class','hidden','aria-hidden','aria-label','data-state']});
  document.addEventListener('input', event => { if (event.target.closest?.(selector)) { revealAfterInput = !event.isComposing; sync(); } }, true);
  document.addEventListener('focusin', event => { if (event.target.closest?.(selector)) sync(); }, true);
  window.addEventListener('resize', sync);
  window.visualViewport?.addEventListener('resize', sync);
  window.__chatgptSwiftComposerLayout = {
    sync,
    diagnostics: () => {
      const editor = activeEditor || findEditor();
      if (!editor) return {active:false};
      const rect = editor.getBoundingClientRect();
      return {active:editor.getAttribute('data-chatgpt-swift-composer-layout') === 'active', textLength:textOf(editor).length,
        rect:[Math.round(rect.x),Math.round(rect.y),Math.round(rect.width),Math.round(rect.height)],
        client:[editor.clientWidth,editor.clientHeight],scroll:[editor.scrollWidth,editor.scrollHeight,editor.scrollTop],
        overflowY:getComputedStyle(editor).overflowY,ancestors:chainFor(editor).slice(1,7).map(el => {const r=el.getBoundingClientRect(); return [Math.round(r.width),Math.round(r.height),getComputedStyle(el).overflowY];})};
    }
  };
  sync();
  window.addEventListener('pagehide', event => { if (!event.persisted) { clearTimeout(scheduled); observer.disconnect(); detach(); } });
  window.addEventListener('pageshow', sync);
})();
"""#

// WebKit can paint the official Work composer shell with a white surface and
// no visible edge, making it disappear against the page even though the editor
// and its controls are mounted. Add only a subtle boundary to that shell. Do
// not change its dimensions, overflow, children, or control row.
let workComposerSurfaceFixScript = #"""
(() => {
  const host = location.hostname.toLowerCase();
  if (window !== window.top || location.protocol !== 'https:' ||
      (location.port && location.port !== '443') ||
      !(host === 'chatgpt.com' || host.endsWith('.chatgpt.com') ||
        host === 'chat.openai.com' || host.endsWith('.chat.openai.com'))) return;
  if (window.__chatgptSwiftWorkComposerSurfaceFix) return;
  const selector = '[role="textbox"][contenteditable="true"][aria-label*="Work" i], [role="textbox"][contenteditable="true"][aria-label*="工作"]';
  const style = document.createElement('style');
  style.id = 'chatgpt-swift-work-composer-surface';
  style.textContent = `
    [data-chatgpt-swift-work-surface="active"] {
      border: 1px solid rgba(0,0,0,.12) !important;
      box-shadow: 0 1px 2px rgba(0,0,0,.04), 0 4px 18px rgba(0,0,0,.025) !important;
    }
    [data-chatgpt-swift-work-surface="active"] button,
    [data-chatgpt-swift-work-surface="active"] [role="button"],
    [data-chatgpt-swift-work-surface="active"] [role="combobox"] {
      opacity: 1 !important;
      visibility: visible !important;
      filter: none !important;
      z-index: 12 !important;
      -webkit-text-fill-color: currentColor !important;
      transform: translateZ(0) !important;
      will-change: transform !important;
    }
  `;
  (document.head || document.documentElement).appendChild(style);
  const visible = element => {
    if (!element?.isConnected || element.closest('[hidden],[inert],[aria-hidden="true"],[data-state="closed"]')) return false;
    const rect = element.getBoundingClientRect(), style = getComputedStyle(element);
    return rect.width > 1 && rect.height > 1 && style.display !== 'none' && style.visibility !== 'hidden' && style.opacity !== '0';
  };
  const ancestors = editor => {
    const result = [];
    // The Work composer is nested below several layout/route wrappers. WebKit's
    // anchor visibility state can be inherited through the whole chain, so a
    // shallow repair leaves the outer composer surface invisible after reload.
    for (let node = editor.parentElement, i = 0; node && i < 64; node = node.parentElement, i++) {
      result.push(node);
      if (node === document.body || node === document.documentElement) break;
    }
    return result;
  };
  const saved = new Map();
  let activeShell = null, timer = 0;
  const remember = (element, property) => {
    let values = saved.get(element);
    if (!values) { values = new Map(); saved.set(element, values); }
    if (!values.has(property)) values.set(property, [element.style.getPropertyValue(property), element.style.getPropertyPriority(property)]);
  };
  const write = (element, property, value) => {
    remember(element, property);
    if (element.style.getPropertyValue(property) !== value || element.style.getPropertyPriority(property) !== 'important') {
      element.style.setProperty(property, value, 'important');
    }
  };
  const restore = () => {
    for (const [element, values] of saved) {
      for (const [property, [value, priority]] of values) {
        if (value) element.style.setProperty(property, value, priority);
        else element.style.removeProperty(property);
      }
      element.removeAttribute('data-chatgpt-swift-work-surface');
    }
    saved.clear(); activeShell = null;
  };
  const findShell = editor => {
    const editorRect = editor.getBoundingClientRect();
    const candidates = ancestors(editor).filter(element => {
      const rect = element.getBoundingClientRect();
      return rect.width >= editorRect.width - 2 && rect.width <= editorRect.width + 48 &&
        rect.height >= editorRect.height + 30 && rect.height <= editorRect.height + 180 && visible(element);
    });
    return candidates[candidates.length - 1] || null;
  };
  const sync = () => {
    timer = 0;
    const editor = Array.from(document.querySelectorAll(selector)).find(visible);
    if (!editor) { if (activeShell) restore(); return; }
    const shell = findShell(editor);
    if (!shell) { if (activeShell) restore(); return; }
    if (activeShell && activeShell !== shell) restore();
    activeShell = shell;
    shell.setAttribute('data-chatgpt-swift-work-surface', 'active');
    write(editor, 'position-visibility', 'always');
    const rect = shell.getBoundingClientRect();
    const editorRect = editor.getBoundingClientRect();
    for (const ancestor of ancestors(editor)) {
      const r = ancestor.getBoundingClientRect(), s = getComputedStyle(ancestor);
      if (s.display !== 'contents') write(ancestor, 'position-visibility', 'always');
      if (!shell.contains(ancestor)) continue;
      if (r.width + 8 < editorRect.width || r.height < editorRect.height || !/(auto|scroll|clip)/.test(s.overflow)) continue;
      write(ancestor, 'overflow', 'visible');
      write(ancestor, 'overflow-x', 'visible');
      write(ancestor, 'overflow-y', 'visible');
    }
    const allControls = Array.from(shell.querySelectorAll('button,[role="button"],[role="combobox"],[aria-haspopup]'));
    const controlVisible = element => {
      if (!element?.isConnected) return false;
      const r=element.getBoundingClientRect(), s=getComputedStyle(element);
      return r.width>1 && r.height>1 && s.display!=='none' && s.visibility!=='hidden' && s.opacity!=='0';
    };
    for (const control of allControls.filter(controlVisible).filter(node => /模型|推理|听写|发送|语音|model|reason|dictate|send|voice/i.test(node.getAttribute('aria-label') || node.textContent?.trim() || ''))) {
      const r = control.getBoundingClientRect();
      if (r.left < rect.left - 8 || r.right > rect.right + 8 || r.top < rect.top || r.bottom > rect.bottom + 12) continue;
      for (let parent = control.parentElement, depth = 0; parent && depth < 5; parent = parent.parentElement, depth++) {
        if (parent === shell.parentElement) break;
        write(parent, 'position', 'relative');
        write(parent, 'z-index', '12');
        write(parent, 'position-visibility', 'always');
        write(parent, 'opacity', '1');
        write(parent, 'visibility', 'visible');
        write(parent, 'filter', 'none');
      }
      write(control, 'opacity', '1');
      write(control, 'visibility', 'visible');
      write(control, 'filter', 'none');
      write(control, 'position', 'relative');
      write(control, 'z-index', '12');
      write(control, 'position-visibility', 'always');
      for (const child of control.querySelectorAll('*')) {
        const childStyle = getComputedStyle(child);
        if (childStyle.visibility === 'hidden' || childStyle.display === 'none' || childStyle.opacity === '0') continue;
        write(child, 'transform', 'translateZ(0)');
      }
    }
  };
  const schedule = () => { if (!timer) timer = setTimeout(sync, 0); };
  const repaint = () => {
    if (!activeShell?.isConnected) return;
    void activeShell.offsetHeight;
    if (getComputedStyle(activeShell).transform === 'none') write(activeShell, 'transform', 'translateZ(0)');
    requestAnimationFrame(() => { if (activeShell?.isConnected) void activeShell.getBoundingClientRect(); });
  };
  const observer = new MutationObserver(schedule);
  observer.observe(document.documentElement, { childList:true, subtree:true, attributes:true,
    attributeFilter:['aria-label','class','style','hidden','aria-hidden','data-state'] });
  window.addEventListener('resize', schedule);
  window.visualViewport?.addEventListener('resize', schedule);
  document.addEventListener('toggle', () => { schedule(); setTimeout(repaint, 0); }, true);
  document.addEventListener('click', () => { schedule(); setTimeout(repaint, 0); }, true);
  window.__chatgptSwiftWorkComposerSurfaceFix = { sync, diagnostics: () => ({
    active:!!activeShell?.isConnected,
    marked:activeShell?.getAttribute('data-chatgpt-swift-work-surface') || '',
    rect:activeShell ? (() => { const r=activeShell.getBoundingClientRect(); return [Math.round(r.x),Math.round(r.y),Math.round(r.width),Math.round(r.height)]; })() : null
  })};
  sync(); repaint();
  window.addEventListener('pagehide', event => {
    if (event.persisted) return; // The same document and its scripts resume on Back.
    clearTimeout(timer); observer.disconnect(); restore(); style.remove();
  });
  window.addEventListener('pageshow', schedule);
})();
"""#

let composerPlusPopoverFixScript = #"""
(() => {
  const host = location.hostname.toLowerCase();
  if (window !== window.top || location.protocol !== 'https:' ||
      (location.port && location.port !== '443') ||
      !(host === 'chatgpt.com' || host.endsWith('.chatgpt.com') ||
        host === 'chat.openai.com' || host.endsWith('.chat.openai.com'))) return;
  if (window.__chatgptSwiftPlusPopoverFix) return;
  const blocked = () => location.pathname.startsWith('/cdn-cgi/') ||
    !!document.querySelector('iframe[src*="challenges.cloudflare.com"],.cf-turnstile,#cf-challenge-running,#challenge-stage,[data-cf-challenge]');
  const triggerSelector = '#composer-plus-btn,button[data-testid="composer-plus-btn"],button[aria-label^="添加文件"],button[aria-label="添加附件"],button[aria-label^="Add files"],button[aria-label^="Attach"]';
  const menuSelector = '.popover,[popover],[role="menu"]';
  const editorSelector = '#prompt-textarea,textarea,[contenteditable="true"],#mobile-composer-prompt';
  const visible = el => {
    if (!el?.isConnected || el.closest('[hidden],[inert],[aria-hidden="true"],[data-state="closed"]')) return false;
    const rect = el.getBoundingClientRect(), style = getComputedStyle(el);
    return rect.width > 0 && rect.height > 0 && style.display !== 'none' && style.visibility !== 'hidden';
  };
  const clamp = (n, low, high) => Math.max(low, Math.min(n, high));
  const rectSummary = r => ({x:Math.round(r.left),y:Math.round(r.top),w:Math.round(r.width),h:Math.round(r.height)});
  const saved = new Map();
  let lastFix = null, lastClick = 0, timer = 0, resizeTargets = [];
  let menuOpen = false;
  let currentTrigger = null, menuTargets = [], discovering = false, discoveryTimer = 0;
  let trackingViewport = false;
  const stats = {wakes:0, skips:0, lastReason:'init', placementMs:0, maxPlacementMs:0};
  const wakeSelector = triggerSelector + ',' + menuSelector;
  const write = (el, property, value) => {
    let properties = saved.get(el);
    if (!properties) { properties = new Map(); saved.set(el, properties); }
    if (!properties.has(property)) properties.set(property, [el.style.getPropertyValue(property), el.style.getPropertyPriority(property)]);
    if (el.style.getPropertyValue(property) !== value || el.style.getPropertyPriority(property) !== 'important') el.style.setProperty(property, value, 'important');
  };
  const restore = el => {
    for (const [property, [value, priority]] of saved.get(el) || []) {
      if (value) el.style.setProperty(property, value, priority);
      else el.style.removeProperty(property);
    }
    delete el.dataset.chatgptSwiftPlusFixed;
    saved.delete(el);
  };
  const composerFor = trigger => {
    for (let el = trigger.parentElement; el && el !== document.body; el = el.parentElement) {
      const editor = el.querySelector(editorSelector);
      if (editor && visible(editor)) return {element:el, editor};
    }
    return null;
  };
  const findMenus = trigger => {
    const controls = [trigger.getAttribute('popovertarget'), trigger.getAttribute('aria-controls')].filter(Boolean);
    const candidates = new Set([...document.querySelectorAll(menuSelector), ...controls.map(id => document.getElementById(id)).filter(Boolean)]);
    const menus = [];
    for (const el of candidates) {
      if (!visible(el) || el.matches('[role="tooltip"]') || el.querySelector('[role="tooltip"]')) continue;
      // Only the plus button's controlled panel or its upload menu is eligible.
      // A nearby tooltip, profile menu or a chat message must never become a menu.
      const uploadMenu = /添加照片和文件|从电脑上传|Add photos|Upload from computer/i.test(el.textContent || '');
      if (!controls.includes(el.id) && !uploadMenu) continue;
      const box = el.closest('[data-radix-popper-content-wrapper]') || el;
      if (!menus.some(menu => menu.box === box)) menus.push({box, content:el});
    }
    return menus.filter(menu => !menus.some(other => other !== menu && other.box.contains(menu.box)));
  };
  const reposition = (reason) => {
    const trigger = Array.from(document.querySelectorAll(triggerSelector)).find(visible);
    currentTrigger = trigger || null;
    const composer = trigger && composerFor(trigger);
    const menus = !blocked() && composer ? findMenus(trigger) : [];
    const keep = new Set(menus.flatMap(({box,content}) => [box,content]));
    for (const el of saved.keys()) if (!keep.has(el)) restore(el);
    menuOpen = !!(composer && menus.length);
    menuTargets = menus.map(menu => menu.box);
    if (menuOpen) { discovering = false; clearTimeout(discoveryTimer); }
    trackViewport(menuOpen);
    if (!composer || !menus.length) { watchSizes([]); return; }
    // Read phase: batch all geometry reads before any style write to avoid
    // interleaved read/write layout thrash across menus.
    const anchor = trigger.getBoundingClientRect(), editor = composer.editor.getBoundingClientRect();
    const view = window.visualViewport;
    const bounds = {left:(view?.offsetLeft || 0)+12,top:(view?.offsetTop || 0)+12,
      right:(view?.offsetLeft || 0)+(view?.width || innerWidth)-12,
      bottom:(view?.offsetTop || 0)+(view?.height || innerHeight)-12};
    // Reserve the whole editable region, not just the bottom-row plus button.
    const below = Math.max(anchor.bottom, editor.bottom) + 8;
    const above = Math.min(anchor.top, editor.top) - 8;
    const roomBelow = Math.max(0, bounds.bottom - below), roomAbove = Math.max(0, above - bounds.top);
    const plans = [];
    for (const {box,content} of menus) {
      const before = box.getBoundingClientRect();
      const scaleX = before.width / (box.offsetWidth || before.width);
      const scaleY = before.height / (box.offsetHeight || before.height);
      const naturalHeight = Math.max(box.scrollHeight, content.scrollHeight, box.offsetHeight) * scaleY;
      // Prefer below, including a scrollable menu, rather than cover a long draft.
      const placement = roomBelow >= Math.min(naturalHeight, 144) || roomBelow >= roomAbove ? 'bottom' : 'top';
      const room = placement === 'bottom' ? roomBelow : roomAbove;
      if (room < 1) continue;
      plans.push({box,content,before,scaleX,scaleY,placement,room});
    }
    // Write phase: no geometry reads except the single transformed-ancestor origin
    // probe and the final verification rect per menu.
    for (const {box,content,before,scaleX,scaleY,placement,room} of plans) {
      write(box,'box-sizing','border-box');
      write(box,'max-width',Math.max(1,(bounds.right-bounds.left)/scaleX)+'px');
      write(box,'max-height',(room/scaleY)+'px');
      write(box,'overflow-y','auto');
      if (content !== box) {
        write(content,'max-height',(room/scaleY)+'px');
        write(content,'overflow-y','auto');
      }
      write(box,'position','fixed');
      write(box,'right','auto');
      write(box,'bottom','auto');
      write(box,'margin','0');
      write(box,'transform','none');
      write(box,'translate','none');
      write(box,'position-anchor','auto');
      write(box,'position-area','none');
      write(box,'left','0px');
      write(box,'top','0px');
      // Fixed positioning can still be relative to a transformed/contained ancestor.
      // Measure that origin instead of writing viewport coordinates into its space.
      const origin = box.getBoundingClientRect();
      const left = clamp(anchor.left,bounds.left,bounds.right-origin.width);
      const top = placement === 'bottom' ? below : above-origin.height;
      write(box,'left',((left-origin.left)/scaleX)+'px');
      write(box,'top',((top-origin.top)/scaleY)+'px');
      box.dataset.chatgptSwiftPlusFixed = placement;
      lastFix = {placement,triggerRect:rectSummary(anchor),menuRectBefore:rectSummary(before),
        menuRect:rectSummary(box.getBoundingClientRect()),left:Math.round(left),top:Math.round(top)};
    }
    watchSizes([trigger,composer.editor,composer.element,...menus.flatMap(m => [m.box,m.content])]);
  };
  const schedule = (reason) => {
    if (timer) return;
    // Closed menus ignore scroll/resize/viewport/input wakeups: those fire constantly
    // during long-conversation streaming and scrolling but cannot affect placement
    // until the menu mounts. Click/toggle/mutation still wake to detect opening.
    const reasonText = String(reason || 'unknown');
    if (!menuOpen && (reasonText === 'scroll' || reasonText === 'resize' || reasonText === 'viewport' || reasonText === 'input')) {
      stats.skips++; stats.lastReason = ('skip-closed:' + reasonText).slice(0, 64);
      return;
    }
    stats.wakes++; stats.lastReason = String(reason || 'unknown').slice(0, 64);
    // Hidden WKWebViews suspend animation frames; a bounded task also covers
    // menu mount, background activation and layout tests without a polling loop.
    timer = setTimeout(() => {
      timer = 0;
      mutations.disconnect();
      const started = performance.now();
      try { reposition(reason); } finally {
        const elapsed = performance.now() - started;
        stats.placementMs += elapsed; stats.maxPlacementMs = Math.max(stats.maxPlacementMs,elapsed);
        observeMutations();
      }
    }, 0);
  };
  const sizes = new ResizeObserver(() => schedule('resize'));
  const watchSizes = elements => {
    const next = Array.from(new Set(elements));
    if (next.length === resizeTargets.length && next.every(el => resizeTargets.includes(el))) return;
    sizes.disconnect(); resizeTargets = next;
    next.forEach(el => sizes.observe(el));
  };
  const nodeRelevant = node => {
    if (!(node instanceof Element)) return false;
    if (node.matches(wakeSelector)) return true;
    // Only inspect element subtrees; text-token appends (Text nodes) never qualify.
    if (node.childElementCount && node.querySelector(wakeSelector)) return true;
    return false;
  };
  const targetRelevant = target => {
    if (!(target instanceof Element)) return false;
    if (saved.has(target)) return true;
    if (target.matches(wakeSelector)) return true;
    if (target.closest(wakeSelector)) return true;
    return false;
  };
  const mutations = new MutationObserver(records => {
    let relevant = false, reason = '';
    for (const record of records) {
      if (record.type === 'attributes') {
        if (targetRelevant(record.target)) { relevant = true; reason = 'attr:' + (record.attributeName || ''); break; }
        continue;
      }
      if (saved.has(record.target) || targetRelevant(record.target)) { relevant = true; reason = 'childlist-target'; break; }
      for (const node of record.addedNodes) {
        if (node.nodeType !== 1) continue;
        if (nodeRelevant(node)) { relevant = true; reason = 'childlist-added'; break; }
      }
      if (relevant) break;
      for (const node of record.removedNodes) {
        if (node.nodeType !== 1) continue;
        if (nodeRelevant(node) || saved.has(node)) { relevant = true; reason = 'childlist-removed'; break; }
      }
      if (relevant) break;
    }
    if (relevant) schedule(reason);
    else { stats.skips++; stats.lastReason = 'skip-mutation'; }
  });
  const observeMutations = () => {
    mutations.disconnect();
    const attributes = {attributes:true, attributeFilter:['style','class','hidden','data-state','aria-expanded','aria-hidden']};
    if (currentTrigger?.isConnected) mutations.observe(currentTrigger,attributes);
    for (const box of menuTargets) {
      if (!box.isConnected) continue;
      mutations.observe(box,{...attributes,childList:true,subtree:true});
      if (box.parentElement) mutations.observe(box.parentElement,{childList:true});
    }
    // Portal discovery is bounded to an explicit open attempt. Conversation mutations
    // are never observed while idle; ordinary composer edits cannot cause placement.
    if (discovering) mutations.observe(document.documentElement,{childList:true,subtree:true});
  };
  const beginDiscovery = () => {
    discovering = true; clearTimeout(discoveryTimer);
    discoveryTimer = setTimeout(() => { discovering=false; observeMutations(); },1500);
    observeMutations();
  };
  const onScroll = () => schedule('scroll');
  const onResize = () => schedule('resize');
  const onViewport = () => schedule('viewport');
  const onInput = event => { if (event.target instanceof Element && event.target.matches(editorSelector)) schedule('input'); };
  const trackViewport = enabled => {
    if (trackingViewport === enabled) return;
    trackingViewport = enabled;
    const method = enabled ? 'addEventListener' : 'removeEventListener';
    document[method]('input',onInput,true);
    document[method]('scroll',onScroll,true);
    window[method]('resize',onResize);
    window.visualViewport?.[method]('resize',onViewport);
    window.visualViewport?.[method]('scroll',onViewport);
  };
  const diagnose = () => {
    const triggers = Array.from(document.querySelectorAll(triggerSelector)).filter(visible);
    const menus = triggers.flatMap(findMenus);
    return {version:4,vw:innerWidth,vh:innerHeight,open:menuOpen,discovering,
      wakes:stats.wakes,skips:stats.skips,lastReason:stats.lastReason,
      placementMs:Math.round(stats.placementMs*100)/100,maxPlacementMs:Math.round(stats.maxPlacementMs*100)/100,
      triggers:triggers.map(el => ({label:el.getAttribute('aria-label') || el.id,rect:rectSummary(el.getBoundingClientRect())})),
      menus:menus.map(({box}) => ({kind:'plus',rect:rectSummary(box.getBoundingClientRect()),open:visible(box),fixed:box.dataset.chatgptSwiftPlusFixed || ''})),
      lastClickMsAgo:lastClick ? Date.now()-lastClick : -1,lastFix};
  };
  window.__chatgptSwiftPlusPopoverFix = {reposition:schedule,diagnose};
  document.addEventListener('click',event => {
    if (event.target instanceof Element && event.target.closest(triggerSelector)) {
      lastClick=Date.now(); beginDiscovery(); schedule('click');
    }
  },true);
  document.addEventListener('toggle',event => {
    if (event.target?.matches?.(menuSelector)) schedule('toggle');
  },true);
  window.addEventListener('pagehide',() => { clearTimeout(discoveryTimer); mutations.disconnect(); sizes.disconnect(); trackViewport(false); });
  observeMutations();
  schedule('init');
})();
"""#

// ChatGPT's popover polyfill applies UA-like chrome and focuses the first button even
// without autofocus. Reset only its transparent shells and keep native text selection intact.
let popoverChromeFixScript = #"""
(() => {
  const host = location.hostname.toLowerCase();
  if (window !== window.top || location.protocol !== 'https:' ||
      (location.port && location.port !== '443') ||
      !(host === 'chatgpt.com' || host.endsWith('.chatgpt.com') ||
        host === 'chat.openai.com' || host.endsWith('.chat.openai.com'))) return;
  if (window.__chatgptSwiftPopoverCompatibility) return;
  const selectionPanel = '[popover="manual"][style*="--targeted-action-selection"]';
  const tooltipPanel = '[popover][role="tooltip"]';
  const panelSelector = selectionPanel + ',' + tooltipPanel;
  const style = document.createElement('style');
  style.id = 'chatgpt-swift-popover-chrome';
  style.textContent = `
    ${panelSelector} {
      border: 0 !important; outline: none !important; padding: 0 !important;
      background: transparent !important; box-shadow: none !important;
    }
    [role="tooltip"], [role="tooltip"] * {
      pointer-events: none !important;
    }
    [data-radix-popper-content-wrapper]:has([role="tooltip"]) { pointer-events: none !important; }
    [data-swift-popover-positioned] {
      position: fixed !important; inset: auto !important; margin: 0 !important;
      left: var(--swift-popover-x) !important; top: var(--swift-popover-y) !important;
      transform: none !important; translate: none !important;
      position-anchor: auto !important; position-area: none !important;
      position-try-fallbacks: none !important; position-visibility: always !important;
    }
  `;
  (document.head || document.documentElement).appendChild(style);
  const open = el => el.isConnected && (el.classList.contains(':popover-open') || el.matches(':popover-open'));
  const rectSummary = r => r ? {x:r.x,y:r.y,w:r.width,h:r.height} : null;
  const selectedRect = () => {
    const s = getSelection();
    if (!s || s.isCollapsed || !s.rangeCount) return null;
    const element = s.anchorNode?.nodeType === 1 ? s.anchorNode : s.anchorNode?.parentElement;
    if (!element?.closest('main,[data-message-author-role]') ||
        element.closest('[contenteditable="true"],textarea,input,' + panelSelector)) return null;
    const r = s.getRangeAt(0).getBoundingClientRect();
    return r.width || r.height ? r : null;
  };
  const tooltipAnchor = el => {
    const name = el.style.getPropertyValue('position-anchor').trim();
    if (name) {
      const candidates = [...document.querySelectorAll('[style*="anchor-name"]'),
        ...el.parentElement.querySelectorAll('button,a,[tabindex]')];
      const anchor = candidates.find(x => x !== el && getComputedStyle(x).getPropertyValue('anchor-name').split(/[,\s]+/).includes(name));
      if (anchor) return anchor.getBoundingClientRect();
    }
    // Some page versions assign the anchor through a CSS rule on a sibling button.
    const trigger = el.parentElement.querySelector('button[aria-describedby],#composer-plus-btn');
    return trigger ? trigger.getBoundingClientRect() : null;
  };
  const positioned = new Set();
  let hasOpenPanel = false;
  const clearPosition = el => {
    el.removeAttribute('data-swift-popover-positioned');
    el.style.removeProperty('--swift-popover-x'); el.style.removeProperty('--swift-popover-y');
    positioned.delete(el);
  };
  const place = (el, anchor, kind) => {
    const view = window.visualViewport;
    const minX = (view?.offsetLeft || 0) + 8, minY = (view?.offsetTop || 0) + 8;
    const maxX = minX + (view?.width || innerWidth) - 16, maxY = minY + (view?.height || innerHeight) - 16;
    if (anchor.bottom < minY || anchor.top > maxY) return;
    if (!positioned.has(el)) {
      el.style.setProperty('--swift-popover-x','0px'); el.style.setProperty('--swift-popover-y','0px');
      el.setAttribute('data-swift-popover-positioned',kind);
    }
    const r = el.getBoundingClientRect();
    if (!r.width || !r.height) return;
    const scaleX = r.width / (el.offsetWidth || r.width), scaleY = r.height / (el.offsetHeight || r.height);
    // Keep ChatGPT's own actions to the side of the selection so PopClip can occupy
    // its normal upper/left position without either floating surface covering the other.
    let left, top;
    if (kind === 'selection') {
      const topAligned = Math.max(minY, Math.min(anchor.top + (anchor.height-r.height)/2, maxY-r.height));
      if (anchor.right + 8 + r.width <= maxX) {
        left = anchor.right + 8;
        top = topAligned;
      } else if (anchor.left - 8 - r.width >= minX) {
        left = anchor.left - r.width - 8;
        top = topAligned;
      } else {
        const above = anchor.top-r.height-8, below = anchor.bottom+8;
        left = Math.max(minX, Math.min(anchor.left + (anchor.width-r.width)/2, maxX-r.width));
        top = below+r.height <= maxY ? below : above;
      }
    } else {
      const above = anchor.top-r.height-8, below = anchor.bottom+8;
      left = Math.max(minX,Math.min(anchor.left + (anchor.width-r.width)/2,maxX-r.width));
      top = below+r.height <= maxY ? below : above;
    }
    // Adjust from the existing position without briefly moving the panel to the corner.
    const adjust = (property, delta) => {
      if (Math.abs(delta) < 0.5) return;
      const previous = parseFloat(el.style.getPropertyValue(property)) || 0;
      el.style.setProperty(property,(previous+delta)+'px');
    };
    const targetTop = Math.max(minY,Math.min(top,maxY-r.height));
    adjust('--swift-popover-x',(left-r.left)/scaleX);
    adjust('--swift-popover-y',(targetTop-r.top)/scaleY);
    // WebKit can retain the native popover shell's fractional border metrics after
    // the first CSS-variable write. Correct from the rendered rect once more so the
    // action row stays vertically centered on the selection instead of drifting by
    // a platform-dependent subpixel amount.
    const placed = el.getBoundingClientRect();
    adjust('--swift-popover-x',(left-placed.left)/scaleX);
    adjust('--swift-popover-y',(targetTop-placed.top)/scaleY);
    positioned.add(el);
  };
  const reposition = () => {
    for (const el of [...positioned]) if (!open(el)) clearPosition(el);
    const panels = [...document.querySelectorAll(panelSelector)];
    hasOpenPanel = panels.some(open);
    for (const el of panels) {
      if (!open(el)) continue;
      const kind = el.matches(selectionPanel) ? 'selection' : 'tooltip';
      const anchor = kind === 'selection' ? selectedRect() : tooltipAnchor(el);
      if (anchor) place(el,anchor,kind);
    }
  };
  let timer = 0;
  const schedule = (reason = 'unknown') => {
    if (timer) return;
    if (!hasOpenPanel && ['selection', 'scroll', 'resize', 'viewport'].includes(reason)) return;
    timer = setTimeout(() => { timer=0; reposition(); },0);
  };
  document.addEventListener('beforetoggle',event => {
    if (event.newState !== 'open' || !event.target.matches?.(selectionPanel) || !selectedRect()) return;
    // The polyfill searches tabindex, including ordinary buttons, synchronously after beforetoggle.
    // Restore every attribute before the next event so click and keyboard navigation remain native.
    const elements = [event.target,...event.target.querySelectorAll('button,a[href],input,select,textarea,[tabindex],[autofocus]')];
    const saved = elements.map(el => [el,el.getAttribute('tabindex'),el.getAttribute('autofocus')]);
    for (const [el] of saved) { el.tabIndex=-1; el.removeAttribute('autofocus'); }
    queueMicrotask(() => {
      for (const [el,tabindex,autofocus] of saved) {
        if (tabindex === null) el.removeAttribute('tabindex'); else el.setAttribute('tabindex',tabindex);
        if (autofocus !== null) el.setAttribute('autofocus',autofocus);
      }
      schedule();
    });
  },true);
  document.addEventListener('selectionchange',() => schedule('selection'),true);
  document.addEventListener('toggle',() => schedule('toggle'),true);
  document.addEventListener('scroll',() => schedule('scroll'),{capture:true,passive:true});
  window.addEventListener('resize',() => schedule('resize'),{passive:true});
  window.visualViewport?.addEventListener('resize',() => schedule('viewport'));
  window.visualViewport?.addEventListener('scroll',() => schedule('viewport'));
  document.fonts?.ready.then(() => schedule('fonts'));
  window.__chatgptSwiftPopoverCompatibility = {diagnose:() => ({
    selectionLength:String(getSelection()).length,selectionRect:rectSummary(selectedRect()),
    panels:[...document.querySelectorAll(panelSelector)].filter(open).map(el => ({
      kind:el.matches(selectionPanel)?'selection':'tooltip',rect:rectSummary(el.getBoundingClientRect()),
      anchor:el.matches(tooltipPanel)?rectSummary(tooltipAnchor(el)):null}))
  })};
  schedule();
})();
"""#

let nativeShimScript = """
(() => {
  if (window.__wkNativeShim) return;
  try {
    Object.defineProperty(window, '__wkNativeShim', { value: true, configurable: false, writable: false });
  } catch (_) {}

  const origToString = Function.prototype.toString;
  const fakeMap = new WeakMap();

  const patchedToString = function toString() {
    try {
      if (fakeMap.has(this)) return fakeMap.get(this);
    } catch (_) {}
    return origToString.call(this);
  };

  try {
    fakeMap.set(patchedToString, 'function toString() { [native code] }');
    fakeMap.set(origToString, 'function toString() { [native code] }');
  } catch (_) {}

  try {
    Object.defineProperty(Function.prototype, 'toString', {
      value: patchedToString,
      writable: true,
      configurable: true
    });
  } catch (_) {}

  const markFake = (fn, name) => {
    try {
      if (typeof fn === 'function' && typeof name === 'string') {
        fakeMap.set(fn, 'function ' + name + '() { [native code] }');
      }
    } catch (_) {}
    return fn;
  };
  markFake(markFake, 'markFake');

  try {
    Object.defineProperty(window, '__wkMarkNative', {
      value: markFake,
      writable: false,
      configurable: false
    });
  } catch (_) {}
})();
"""
