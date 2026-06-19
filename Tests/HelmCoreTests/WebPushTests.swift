import XCTest
import CryptoKit
@testable import HelmCore

final class WebPushTests: XCTestCase {
    func testBase64URLRoundTrip() {
        let data = Data([0, 1, 2, 250, 255, 65, 66])
        XCTAssertEqual(WebPush.b64urlDecode(WebPush.b64url(data)), data)
    }

    func testVAPIDPublicKeyIsUncompressedPoint() throws {
        let priv = WebPush.generateVAPIDPrivateKey()
        let pub = try XCTUnwrap(WebPush.vapidPublicKeyB64url(privateKeyRaw: priv))
        let raw = try XCTUnwrap(WebPush.b64urlDecode(pub))
        XCTAssertEqual(raw.count, 65)      // 0x04 ‖ x(32) ‖ y(32)
        XCTAssertEqual(raw.first, 0x04)
    }

    /// RFC 8291 §5 worked example — proves the aes128gcm encryption is correct
    /// without needing a real device/push service.
    func testEncryptMatchesRFC8291Vector() throws {
        let asPrivate = try XCTUnwrap(WebPush.b64urlDecode("yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw"))
        let uaPublic = try XCTUnwrap(WebPush.b64urlDecode("BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4"))
        let auth = try XCTUnwrap(WebPush.b64urlDecode("BTBZMqHH6r4Tts7J_aSIgg"))
        let salt = try XCTUnwrap(WebPush.b64urlDecode("DGv6ra1nlYgDCS1FRnbzlw"))
        let plaintext = Data("When I grow up, I want to be a watermelon".utf8)
        let expected = "DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A_yl95bQpu6cVPTpK4Mqgkf1CXztLVBSt2Ks3oZwbuwXPXLWyouBWLVWGNWQexSgSxsj_Qulcy4a-fN"

        let ephemeral = try P256.KeyAgreement.PrivateKey(rawRepresentation: asPrivate)
        // Sanity: the derived public key must match the vector's as_public.
        XCTAssertEqual(WebPush.b64url(ephemeral.publicKey.x963Representation),
                       "BP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A8")

        let body = try XCTUnwrap(WebPush.encrypt(payload: plaintext, p256dh: uaPublic, auth: auth,
                                                 salt: salt, ephemeralPrivate: ephemeral))
        XCTAssertEqual(WebPush.b64url(body), expected)
    }
}
