import CryptoKit
import Foundation
import LocalAuthentication
import ObjectiveC
import WebKit

/// An opaque Secure Enclave representation and a peer's public key, not the WebCrypto
/// master key. Only issued when creating an empty, independent website data store.
struct DeviceWebCryptoCredential: Codable, Equatable {
    let enclaveRepresentation: Data
    let peerPublicKey: Data

    static func create() throws -> Self {
        guard SecureEnclave.isAvailable else {
            throw DeviceWebCryptoError.secureEnclaveUnavailable
        }
        let context = LAContext()
        context.interactionNotAllowed = true
        let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(authenticationContext: context)
        return Self(enclaveRepresentation: key.dataRepresentation,
                    peerPublicKey: P256.KeyAgreement.PrivateKey().publicKey.x963Representation)
    }

    func derive(for id: UUID) throws -> Data {
        guard SecureEnclave.isAvailable else {
            throw DeviceWebCryptoError.secureEnclaveUnavailable
        }
        let context = LAContext()
        context.interactionNotAllowed = true
        let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: enclaveRepresentation,
                                                                authenticationContext: context)
        let peer = try P256.KeyAgreement.PublicKey(x963Representation: peerPublicKey)
        let shared = try key.sharedSecretFromKeyAgreement(with: peer)
        let wrappingKey = shared.hkdfDerivedSymmetricKey(using: SHA256.self,
            salt: Data(id.uuidString.utf8), sharedInfo: Data("ChatGPT Swift/WebCrypto/v1".utf8), outputByteCount: 16)
        return wrappingKey.withUnsafeBytes { Data($0) }
    }
}

enum DeviceWebCryptoError: LocalizedError, Equatable {
    case unavailable
    case secureEnclaveUnavailable
    var errorDescription: String? {
        switch self {
        case .unavailable:
            return "无法打开本机保护空间。原数据已保留；请在原 Mac 解锁后重试，或在账号空间菜单切换空间。"
        case .secureEnclaveUnavailable:
            return "当前设备不支持或未启用安全隔区（Secure Enclave），无法创建或解锁本机保护空间。你可以先使用无痕窗口继续浏览。"
        }
    }
}

/// macOS WebKit asks its data-store delegate before consulting the legacy file keychain.
/// Keep this private SPI confined to *new* marked stores. Never return nil/a substitute key
/// or start a webpage in a marked store if the delegate or its credential is unavailable.
@available(macOS 15.0, *)
@MainActor
enum DeviceWebCrypto {
    private static let getter = NSSelectorFromString("_delegate")
    private static let setter = NSSelectorFromString("set_delegate:")
    private static var lifetimeKey: UInt8 = 0

    private final class Delegate: NSObject {
        let key: NSData
        let credential: DeviceWebCryptoCredential?
        init(key: Data, credential: DeviceWebCryptoCredential?) { self.key = key as NSData; self.credential = credential }
        @objc(webCryptoMasterKey:) func webCryptoMasterKey(_ reply: @escaping (NSData) -> Void) { reply(key) }
    }

    static func install(on store: WKWebsiteDataStore, profileID: UUID, credential: DeviceWebCryptoCredential) throws {
        guard store.identifier == profileID, store.isPersistent else {
            throw DeviceWebCryptoError.unavailable
        }
        try attach(to: store, credential: credential) { try credential.derive(for: profileID) }
    }

    static func installForPrivateSession(on store: WKWebsiteDataStore) throws {
        guard !store.isPersistent else { throw DeviceWebCryptoError.unavailable }
        try attach(to: store, credential: nil) { SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) } }
    }

    private static func attach(to store: WKWebsiteDataStore, credential: DeviceWebCryptoCredential?, key makeKey: () throws -> Data) throws {
        // Check the runtime ABI, not just selector names, before calling this private setter.
        guard store.responds(to: getter), store.responds(to: setter),
              let getMethod = class_getInstanceMethod(WKWebsiteDataStore.self, getter),
              let setMethod = class_getInstanceMethod(WKWebsiteDataStore.self, setter),
              let getType = method_getTypeEncoding(getMethod), String(cString: getType) == "@16@0:8",
              let setType = method_getTypeEncoding(setMethod), String(cString: setType) == "v24@0:8@16" else {
            throw DeviceWebCryptoError.unavailable
        }
        if let current = store.perform(getter)?.takeUnretainedValue() {
            guard let ours = objc_getAssociatedObject(store, &lifetimeKey) as? Delegate, current === ours, ours.credential == credential else {
                throw DeviceWebCryptoError.unavailable
            }
            return
        }
        let key = try makeKey()
        guard key.count == 16 else { throw DeviceWebCryptoError.unavailable }
        let delegate = Delegate(key: key, credential: credential)
        // The Objective-C setter returns void; perform(_:with:) assumes an object return.
        typealias Setter = @convention(c) (NSObject, Selector, NSObject) -> Void
        let set = unsafeBitCast(store.method(for: setter), to: Setter.self)
        set(store, setter, delegate)
        guard store.perform(getter)?.takeUnretainedValue() === delegate else { throw DeviceWebCryptoError.unavailable }
        // WKWebsiteDataStore holds its delegate weakly. Its key must live exactly as long
        // as this store (including popup/quick windows and worker requests).
        objc_setAssociatedObject(store, &lifetimeKey, delegate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }
}
