import Foundation
import Security
import CryptoKit

/// A browser push subscription (from the PWA's pushManager.subscribe()).
public struct PushSubscription: Codable, Sendable, Hashable {
    public var endpoint: String
    public var p256dh: String   // base64url client public key (65 bytes, 0x04‖x‖y)
    public var auth: String     // base64url 16-byte auth secret

    public init(endpoint: String, p256dh: String, auth: String) {
        self.endpoint = endpoint; self.p256dh = p256dh; self.auth = auth
    }
}

/// Minimal Web Push (RFC 8291 `aes128gcm` + RFC 8292 VAPID) using CryptoKit.
public enum WebPush {

    // MARK: base64url

    public static func b64url(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func b64urlDecode(_ s: String) -> Data? {
        var t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while t.count % 4 != 0 { t += "=" }
        return Data(base64Encoded: t)
    }

    // MARK: VAPID

    public static func generateVAPIDPrivateKey() -> Data { P256.Signing.PrivateKey().rawRepresentation }

    public static func vapidPublicKeyB64url(privateKeyRaw: Data) -> String? {
        guard let key = try? P256.Signing.PrivateKey(rawRepresentation: privateKeyRaw) else { return nil }
        return b64url(key.publicKey.x963Representation) // 0x04‖x‖y
    }

    static func vapidJWT(privateKeyRaw: Data, audience: String, subject: String, expEpoch: Int) -> String? {
        guard let key = try? P256.Signing.PrivateKey(rawRepresentation: privateKeyRaw) else { return nil }
        let header = b64url(Data(#"{"typ":"JWT","alg":"ES256"}"#.utf8))
        let claims = b64url(Data("{\"aud\":\"\(audience)\",\"exp\":\(expEpoch),\"sub\":\"\(subject)\"}".utf8))
        let input = "\(header).\(claims)"
        guard let sig = try? key.signature(for: Data(input.utf8)) else { return nil }
        return "\(input).\(b64url(sig.rawRepresentation))" // raw r‖s
    }

    // MARK: Payload encryption (aes128gcm)

    private static func keyData(_ k: SymmetricKey) -> Data { k.withUnsafeBytes { Data($0) } }

    /// Encrypts `payload` for a subscriber. Exposed with explicit salt/ephemeral
    /// key for deterministic testing against the RFC 8291 vector.
    public static func encrypt(payload: Data, p256dh: Data, auth: Data, salt: Data,
                               ephemeralPrivate: P256.KeyAgreement.PrivateKey) -> Data? {
        guard let uaPub = try? P256.KeyAgreement.PublicKey(x963Representation: p256dh),
              let shared = try? ephemeralPrivate.sharedSecretFromKeyAgreement(with: uaPub) else { return nil }
        let asPub = ephemeralPrivate.publicKey.x963Representation // 65 bytes

        let info = Data("WebPush: info\u{0}".utf8) + p256dh + asPub
        let ikm = keyData(shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: auth, sharedInfo: info, outputByteCount: 32))
        let cek = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: ikm), salt: salt,
                                         info: Data("Content-Encoding: aes128gcm\u{0}".utf8), outputByteCount: 16)
        let nonceData = keyData(HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: ikm), salt: salt,
                                         info: Data("Content-Encoding: nonce\u{0}".utf8), outputByteCount: 12))

        var plaintext = payload
        plaintext.append(0x02) // single-record padding delimiter
        guard let nonce = try? AES.GCM.Nonce(data: nonceData),
              let sealed = try? AES.GCM.seal(plaintext, using: cek, nonce: nonce) else { return nil }

        var body = Data()
        body.append(salt)                                   // 16
        var rs = UInt32(4096).bigEndian
        withUnsafeBytes(of: &rs) { body.append(contentsOf: $0) } // record size (4)
        body.append(65)                                     // key id length
        body.append(asPub)                                  // server public key (65)
        body.append(sealed.ciphertext)
        body.append(sealed.tag)
        return body
    }

    // MARK: Send

    /// Sends a push. Blocking (run off-main). Returns whether the push service accepted it.
    @discardableResult
    public static func send(subscription: PushSubscription, payload: Data,
                            vapidPrivateRaw: Data, subject: String, now: Date = Date()) -> Bool {
        guard let p256dh = b64urlDecode(subscription.p256dh),
              let auth = b64urlDecode(subscription.auth),
              let url = URL(string: subscription.endpoint), let host = url.host else { return false }

        var salt = Data(count: 16)
        _ = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        let ephemeral = P256.KeyAgreement.PrivateKey()
        guard let body = encrypt(payload: payload, p256dh: p256dh, auth: auth, salt: salt, ephemeralPrivate: ephemeral),
              let jwt = vapidJWT(privateKeyRaw: vapidPrivateRaw,
                                 audience: "\(url.scheme ?? "https")://\(host)", subject: subject,
                                 expEpoch: Int(now.timeIntervalSince1970) + 12 * 3600),
              let vapidPub = vapidPublicKeyB64url(privateKeyRaw: vapidPrivateRaw) else { return false }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("aes128gcm", forHTTPHeaderField: "Content-Encoding")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue("60", forHTTPHeaderField: "TTL")
        request.setValue("vapid t=\(jwt), k=\(vapidPub)", forHTTPHeaderField: "Authorization")
        request.httpBody = body

        let sem = DispatchSemaphore(value: 0)
        var ok = false
        URLSession.shared.dataTask(with: request) { _, resp, _ in
            if let h = resp as? HTTPURLResponse { ok = (200...299).contains(h.statusCode) }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 10)
        return ok
    }
}
