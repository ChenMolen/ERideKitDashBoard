// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room RSA-2048 & HUID identity manager using Security, CryptoKit, and SecretStoreProtocol.

import CryptoKit
import ERideDomain
import Foundation
import Security

public enum ZeehoPXCIdentityError: LocalizedError, Equatable, Sendable {
    case keyGenerationFailed(Int32)
    case keyExportFailed
    case invalidPublicKey
    case invalidPlaintextLength(Int)
    case invalidCiphertextLength(Int)
    case encryptionFailed(String)
    case decryptionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .keyGenerationFailed(let status): return "RSA-2048 密钥生成失败 (OSStatus \(status))"
        case .keyExportFailed: return "RSA 密钥导出失败"
        case .invalidPublicKey: return "对端 RSA 公钥格式无效"
        case .invalidPlaintextLength(let count): return "PKCS#1 明文长度越界：\(count) 字节（允许 1...245 字节）"
        case .invalidCiphertextLength(let count): return "PKCS#1 密文长度无效：\(count) 字节（需为 256 字节）"
        case .encryptionFailed(let reason): return "RSA 加密失败：\(reason)"
        case .decryptionFailed(let reason): return "RSA 解密失败：\(reason)"
        }
    }
}

public struct ZeehoLoadedIdentity: @unchecked Sendable {
    public let privateKey: SecKey
    public let publicKey: SecKey
    public let privateKeyDER: Data
    public let publicKeyDER: Data
    public let huid: String
}

/// Manages non-permanent RSA-2048 keys and SHA-256 HUID strictly via `SecretStoreProtocol` & `RideLoggerProtocol`.
public final class ZeehoPXCIdentityManager: @unchecked Sendable {
    public static let rsaKeyBits = 2048
    public static let maxPKCS1PlaintextBytes = 245
    public static let rsa2048CiphertextBytes = 256
    public static let privateKeySecretKey = "rsa_private_key_der"
    public static let huidSecretKey = "huid"

    // Standard X.509 SubjectPublicKeyInfo (SPKI) ASN.1 prefix for 2048-bit RSA public key.
    private static let rsa2048SPKIPrefix: [UInt8] = [
        0x30, 0x82, 0x01, 0x22,
        0x30, 0x0D, 0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01, 0x05, 0x00,
        0x03, 0x82, 0x01, 0x0F, 0x00
    ]

    private let lock = NSLock()
    private let profileID: UUID?
    private let pluginID: String
    private let secretStore: (any SecretStoreProtocol)?
    private weak var logger: (any RideLoggerProtocol)?
    private var cachedIdentity: ZeehoLoadedIdentity?

    public init(
        profileID: UUID? = nil,
        pluginID: String = ZeehoDisplayPlugin.pluginID,
        secretStore: (any SecretStoreProtocol)? = nil,
        logger: (any RideLoggerProtocol)? = nil
    ) {
        self.profileID = profileID
        self.pluginID = pluginID
        self.secretStore = secretStore
        self.logger = logger
    }

    public func loadOrCreateIdentity() throws -> ZeehoLoadedIdentity {
        if let cached = lock.withLock({ cachedIdentity }) {
            registerSecrets(huid: cached.huid, privateKeyDER: cached.privateKeyDER)
            return cached
        }

        let (privateKey, publicKey, privateKeyDER, publicKeyDER) = try loadOrGenerateKeypair()
        let huid = loadOrGenerateHUID()
        registerSecrets(huid: huid, privateKeyDER: privateKeyDER)

        let loaded = ZeehoLoadedIdentity(
            privateKey: privateKey,
            publicKey: publicKey,
            privateKeyDER: privateKeyDER,
            publicKeyDER: publicKeyDER,
            huid: huid
        )
        lock.withLock { cachedIdentity = loaded }
        return loaded
    }

    public static func generateEphemeralRSA2048Keypair() throws -> (privateKey: SecKey, publicKey: SecKey, privateKeyDER: Data, publicKeyDER: Data) {
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: rsaKeyBits,
            kSecPrivateKeyAttrs as String: [
                kSecAttrIsPermanent as String: false
            ]
        ]
        var error: Unmanaged<CFError>?
        guard let privateKey = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            let code = Int32((error?.takeRetainedValue() as Error? as NSError?)?.code ?? -1)
            throw ZeehoPXCIdentityError.keyGenerationFailed(code)
        }
        guard let publicKey = SecKeyCopyPublicKey(privateKey) else {
            throw ZeehoPXCIdentityError.keyExportFailed
        }
        var exportPrivErr: Unmanaged<CFError>?
        guard let privateDER = SecKeyCopyExternalRepresentation(privateKey, &exportPrivErr) as Data? else {
            throw ZeehoPXCIdentityError.keyExportFailed
        }
        var exportPubErr: Unmanaged<CFError>?
        guard let publicDER = SecKeyCopyExternalRepresentation(publicKey, &exportPubErr) as Data? else {
            throw ZeehoPXCIdentityError.keyExportFailed
        }
        return (privateKey, publicKey, privateDER, publicDER)
    }

    public static func importPublicKey(derData: Data) throws -> SecKey {
        let bytes = [UInt8](derData)
        guard !bytes.isEmpty else { throw ZeehoPXCIdentityError.invalidPublicKey }

        let keyBytes: [UInt8]
        if bytes.count > rsa2048SPKIPrefix.count && bytes.starts(with: rsa2048SPKIPrefix) {
            keyBytes = Array(bytes.dropFirst(rsa2048SPKIPrefix.count))
        } else {
            keyBytes = bytes
        }

        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPublic,
            kSecAttrKeySizeInBits as String: rsaKeyBits
        ]
        var error: Unmanaged<CFError>?
        guard let secKey = SecKeyCreateWithData(Data(keyBytes) as CFData, attributes as CFDictionary, &error) else {
            throw ZeehoPXCIdentityError.invalidPublicKey
        }
        return secKey
    }

    public static func encryptPKCS1(_ plaintext: Data, with publicKey: SecKey) throws -> Data {
        guard !plaintext.isEmpty, plaintext.count <= maxPKCS1PlaintextBytes else {
            throw ZeehoPXCIdentityError.invalidPlaintextLength(plaintext.count)
        }
        var error: Unmanaged<CFError>?
        guard let encrypted = SecKeyCreateEncryptedData(publicKey, .rsaEncryptionPKCS1, plaintext as CFData, &error) as Data? else {
            let reason = (error?.takeRetainedValue() as Error?)?.localizedDescription ?? "unknown"
            throw ZeehoPXCIdentityError.encryptionFailed(reason)
        }
        return encrypted
    }

    public static func decryptPKCS1(_ ciphertext: Data, with privateKey: SecKey) throws -> Data {
        guard ciphertext.count == rsa2048CiphertextBytes else {
            throw ZeehoPXCIdentityError.invalidCiphertextLength(ciphertext.count)
        }
        var error: Unmanaged<CFError>?
        guard let decrypted = SecKeyCreateDecryptedData(privateKey, .rsaEncryptionPKCS1, ciphertext as CFData, &error) as Data? else {
            let reason = (error?.takeRetainedValue() as Error?)?.localizedDescription ?? "unknown"
            throw ZeehoPXCIdentityError.decryptionFailed(reason)
        }
        return decrypted
    }

    // MARK: - Private Storage Helpers

    private func loadOrGenerateKeypair() throws -> (privateKey: SecKey, publicKey: SecKey, privateKeyDER: Data, publicKeyDER: Data) {
        if let existing = loadSecret(key: Self.privateKeySecretKey),
           case .loaded(let derData) = existing,
           let imported = Self.importPrivateKey(derData: derData) {
            return imported
        }

        let generated = try Self.generateEphemeralRSA2048Keypair()
        try? saveSecret(generated.privateKeyDER, key: Self.privateKeySecretKey)
        return generated
    }

    private func loadOrGenerateHUID() -> String {
        if let existing = loadSecret(key: Self.huidSecretKey),
           case .loaded(let data) = existing,
           let text = String(data: data, encoding: .utf8)?
               .trimmingCharacters(in: .whitespacesAndNewlines),
           text.count >= 16,
           text.utf8.count <= Self.maxPKCS1PlaintextBytes {
            return text
        }

        let fresh = Self.generateHUID()
        try? saveSecret(Data(fresh.utf8), key: Self.huidSecretKey)
        return fresh
    }

    private static func importPrivateKey(derData: Data) -> (privateKey: SecKey, publicKey: SecKey, privateKeyDER: Data, publicKeyDER: Data)? {
        guard !derData.isEmpty else { return nil }
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
            kSecAttrKeySizeInBits as String: rsaKeyBits
        ]
        var error: Unmanaged<CFError>?
        guard let privateKey = SecKeyCreateWithData(derData as CFData, attributes as CFDictionary, &error),
              let publicKey = SecKeyCopyPublicKey(privateKey) else {
            return nil
        }
        var pubErr: Unmanaged<CFError>?
        guard let publicDER = SecKeyCopyExternalRepresentation(publicKey, &pubErr) as Data? else {
            return nil
        }
        return (privateKey, publicKey, derData, publicDER)
    }

    private static func generateHUID() -> String {
        var seed = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, seed.count, &seed)
        let input: Data
        if status == errSecSuccess {
            input = Data(seed)
        } else {
            input = Data((UUID().uuidString + UUID().uuidString).utf8)
        }
        let digest = SHA256.hash(data: input)
        return digest.prefix(16).map { String(format: "%02X", $0) }.joined()
    }

    private func loadSecret(key: String) -> CredentialLoadResult<Data>? {
        guard let secretStore else { return nil }
        if let profileID {
            return secretStore.loadProfileSecret(profileID: profileID, pluginID: pluginID, key: key)
        }
        return secretStore.loadGlobalSecret(scope: pluginID, key: key)
    }

    private func saveSecret(_ data: Data, key: String) throws {
        guard let secretStore else { return }
        if let profileID {
            try secretStore.saveProfileSecret(data, profileID: profileID, pluginID: pluginID, key: key)
        } else {
            try secretStore.saveGlobalSecret(data, scope: pluginID, key: key)
        }
    }

    private func registerSecrets(huid: String, privateKeyDER: Data) {
        guard let logger else { return }
        logger.registerSecret(huid)
        let b64 = privateKeyDER.base64EncodedString()
        if !b64.isEmpty {
            logger.registerSecret(b64)
        }
        let hex = [UInt8](privateKeyDER).map { String(format: "%02x", $0) }.joined()
        if !hex.isEmpty {
            logger.registerSecret(hex)
        }
    }
}
