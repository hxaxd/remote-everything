import Foundation
import Security

enum CertificateInspection {
    static func certificateData(_ certificate: SecCertificate) -> Data {
        SecCertificateCopyData(certificate) as Data
    }

    static func fingerprint(of certificate: SecCertificate) -> String {
        Digest.sha256Hex(certificateData(certificate))
    }

    static func publicKeyPin(of certificate: SecCertificate) -> String? {
        guard let spki = subjectPublicKeyInfo(of: certificate) else { return nil }
        return Digest.base64(Digest.sha256(spki))
    }

    // The pin covers the entire DER SubjectPublicKeyInfo, including its tag and length.
    static func subjectPublicKeyInfo(of certificate: SecCertificate) -> Data? {
        let bytes = [UInt8](certificateData(certificate))
        guard let outer = element(in: bytes, at: 0), outer.tag == 0x30 else { return nil }
        guard let tbs = element(in: bytes, at: outer.contentOffset), tbs.tag == 0x30 else { return nil }
        let tbsEnd = tbs.contentOffset + tbs.contentLength

        var cursor = tbs.contentOffset
        if let version = element(in: bytes, at: cursor), version.tag == 0xA0 {
            cursor = version.contentOffset + version.contentLength
        }
        // serialNumber, signature, issuer, validity, subject — then the key.
        for _ in 0..<5 {
            guard let field = element(in: bytes, at: cursor) else { return nil }
            let end = field.contentOffset + field.contentLength
            guard end <= tbsEnd else { return nil }
            cursor = end
        }
        guard let spki = element(in: bytes, at: cursor), spki.tag == 0x30 else { return nil }
        let spkiStart = cursor
        let end = spki.contentOffset + spki.contentLength
        guard end <= bytes.count else { return nil }
        return Data(bytes[spkiStart..<end])
    }

    private struct DERElement {
        let tag: UInt8
        let contentOffset: Int
        let contentLength: Int
    }

    private static func element(in bytes: [UInt8], at offset: Int) -> DERElement? {
        guard offset >= 0, offset < bytes.count else { return nil }
        let tag = bytes[offset]
        var cursor = offset + 1
        guard cursor < bytes.count else { return nil }
        var length = Int(bytes[cursor])
        cursor += 1
        if length & 0x80 != 0 {
            let count = length & 0x7F
            guard count > 0, count <= 4, cursor + count <= bytes.count else { return nil }
            var value = 0
            for _ in 0..<count {
                value = (value << 8) | Int(bytes[cursor])
                cursor += 1
            }
            length = value
        }
        guard length >= 0, cursor + length <= bytes.count else { return nil }
        return DERElement(tag: tag, contentOffset: cursor, contentLength: length)
    }
}

enum PinnedTrust {
    static func evaluate(_ trust: SecTrust, pin: ServerPin) -> Bool {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first
        else { return false }

        SecTrustSetAnchorCertificates(trust, [leaf] as CFArray)
        SecTrustSetAnchorCertificatesOnly(trust, true)

        var error: CFError?
        guard SecTrustEvaluateWithError(trust, &error) else { return false }

        if let pinned = CertificateInspection.publicKeyPin(of: leaf), pinned == pin.publicKeyPin {
            return true
        }
        return CertificateInspection.fingerprint(of: leaf) == pin.certFingerprint
    }
}
