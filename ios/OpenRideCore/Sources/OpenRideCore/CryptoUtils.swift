import CommonCrypto
import CryptoKit
import Foundation
import Security

public enum OpenRideError: LocalizedError, Equatable {
    case invalidArgument(String)
    case invalidState(String)
    case authenticationFailed(String)
    case timeout(String)
    case unsupported(String)
    case cryptoFailure(String)
    case cancelled
    case commandRejected(status: Int)

    public var errorDescription: String? {
        switch self {
        case .invalidArgument(let msg),
             .invalidState(let msg),
             .authenticationFailed(let msg),
             .timeout(let msg),
             .unsupported(let msg),
             .cryptoFailure(let msg):
            return msg
        case .cancelled:
            return "车辆操作已取消"
        case .commandRejected(let status):
            return "车辆拒绝了此指令（状态码 \(status)）"
        }
    }
}

public enum OpenRideCrypto {
    public static func sha256(_ data: Data) -> Data {
        Data(SHA256.hash(data: data))
    }

    public static func sha1Hex(_ text: String) -> String {
        let digest = Insecure.SHA1.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02X", $0) }.joined()
    }

    public static func md5Hex(_ text: String) -> String {
        let digest = Insecure.MD5.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02X", $0) }.joined()
    }

    public static func hmacSHA256(data: Data, key: Data) -> Data {
        let symmetricKey = SymmetricKey(data: key)
        let mac = HMAC<SHA256>.authenticationCode(for: data, using: symmetricKey)
        return Data(mac)
    }

    public static func aesCBC(data: Data, key: Data, iv: Data, encrypt: Bool) throws -> Data {
        guard key.count == kCCKeySizeAES128, iv.count == kCCBlockSizeAES128 else {
            throw OpenRideError.cryptoFailure("AES-CBC key and IV must be 16 bytes")
        }
        return try ccAES(
            data: data,
            key: key,
            iv: iv,
            options: CCOptions(kCCOptionPKCS7Padding),
            operation: CCOperation(encrypt ? kCCEncrypt : kCCDecrypt)
        )
    }

    public static func aesECB(data: Data, key: Data, encrypt: Bool) throws -> Data {
        guard key.count == kCCKeySizeAES128 else {
            throw OpenRideError.cryptoFailure("AES-ECB key must be 16 bytes")
        }
        return try ccAES(
            data: data,
            key: key,
            iv: nil,
            options: CCOptions(kCCOptionPKCS7Padding | kCCOptionECBMode),
            operation: CCOperation(encrypt ? kCCEncrypt : kCCDecrypt)
        )
    }

    private static func ccAES(
        data: Data,
        key: Data,
        iv: Data?,
        options: CCOptions,
        operation: CCOperation
    ) throws -> Data {
        let outputCapacity = data.count + kCCBlockSizeAES128
        var output = Data(count: outputCapacity)
        var bytesMoved: size_t = 0

        let status: CCCryptorStatus = output.withUnsafeMutableBytes { outBuf in
            data.withUnsafeBytes { inBuf in
                key.withUnsafeBytes { keyBuf in
                    if let iv {
                        return iv.withUnsafeBytes { ivBuf in
                            CCCrypt(
                                operation,
                                CCAlgorithm(kCCAlgorithmAES),
                                options,
                                keyBuf.baseAddress,
                                key.count,
                                ivBuf.baseAddress,
                                inBuf.baseAddress,
                                data.count,
                                outBuf.baseAddress,
                                outputCapacity,
                                &bytesMoved
                            )
                        }
                    } else {
                        return CCCrypt(
                            operation,
                            CCAlgorithm(kCCAlgorithmAES),
                            options,
                            keyBuf.baseAddress,
                            key.count,
                            nil,
                            inBuf.baseAddress,
                            data.count,
                            outBuf.baseAddress,
                            outputCapacity,
                            &bytesMoved
                        )
                    }
                }
            }
        }

        guard status == kCCSuccess else {
            throw OpenRideError.cryptoFailure("AES operation failed (\(status))")
        }
        output.removeSubrange(bytesMoved..<output.count)
        return output
    }

    /// TLS 1.2 PRF using HMAC-SHA256, matching AIMA V1 key derivation.
    public static func tls12PRF(secret: Data, label: String, seed: Data, size: Int) -> Data {
        var input = Data(label.utf8)
        input.append(seed)
        var a = input
        var result = Data()
        while result.count < size {
            a = hmacSHA256(data: a, key: secret)
            var block = Data()
            block.append(a)
            block.append(input)
            result.append(hmacSHA256(data: block, key: secret))
        }
        return Data(result.prefix(size))
    }

    public static func randomBytes(count: Int) -> Data {
        guard count > 0 else { return Data() }
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        if status != errSecSuccess {
            for idx in 0..<count {
                bytes[idx] = UInt8.random(in: 0...255)
            }
        }
        return Data(bytes)
    }

    public static func hex(_ data: Data) -> String {
        data.map { String(format: "%02X", $0) }.joined()
    }

    public static func fromHex(_ value: String) throws -> Data {
        let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count % 2 == 0 else {
            throw OpenRideError.invalidArgument("Hex string must have even length")
        }
        var data = Data(capacity: cleaned.count / 2)
        var index = cleaned.startIndex
        while index < cleaned.endIndex {
            let nextIndex = cleaned.index(index, offsetBy: 2)
            guard let byte = UInt8(cleaned[index..<nextIndex], radix: 16) else {
                throw OpenRideError.invalidArgument("Invalid hex character")
            }
            data.append(byte)
            index = nextIndex
        }
        return data
    }

    public static func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var diff: UInt8 = 0
        for (a, b) in zip(lhs, rhs) {
            diff |= (a ^ b)
        }
        return diff == 0
    }
}

// MARK: - Byte Utilities

public extension Data {
    func u8(_ offset: Int) -> Int {
        Int(self[startIndex + offset])
    }

    func u16(_ offset: Int) -> Int {
        (u8(offset) << 8) | u8(offset + 1)
    }

    func le16(_ offset: Int) -> Int {
        u8(offset) | (u8(offset + 1) << 8)
    }

    func slice(_ start: Int, _ end: Int) -> Data {
        Data(self[(startIndex + start)..<(startIndex + end)])
    }
}

func be16(_ value: Int) throws -> Data {
    guard (0...65535).contains(value) else {
        throw OpenRideError.invalidArgument("be16 value out of range: \(value)")
    }
    return Data([UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)])
}

func le16(_ value: Int) throws -> Data {
    guard (0...65535).contains(value) else {
        throw OpenRideError.invalidArgument("le16 value out of range: \(value)")
    }
    return Data([UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF)])
}

func xorByte(_ data: Data) -> UInt8 {
    data.reduce(0) { $0 ^ $1 }
}

func bcdByte(_ value: Int) -> UInt8 {
    UInt8(((value / 10) << 4) | (value % 10))
}

public struct LocalTimestamp: Equatable, Sendable {
    public let year: Int
    public let month: Int
    public let day: Int
    public let hour: Int
    public let minute: Int
    public let second: Int

    public init(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int) {
        self.year = year
        self.month = month
        self.day = day
        self.hour = hour
        self.minute = minute
        self.second = second
    }

    public static func now(calendar: Calendar = .current, date: Date = Date()) -> LocalTimestamp {
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return LocalTimestamp(
            year: comps.year ?? 2026,
            month: comps.month ?? 1,
            day: comps.day ?? 1,
            hour: comps.hour ?? 0,
            minute: comps.minute ?? 0,
            second: comps.second ?? 0
        )
    }

    var aimaBytes: Data {
        Data([
            UInt8(truncatingIfNeeded: year - 2000),
            UInt8(truncatingIfNeeded: month),
            UInt8(truncatingIfNeeded: day),
            UInt8(truncatingIfNeeded: hour),
            UInt8(truncatingIfNeeded: minute),
            UInt8(truncatingIfNeeded: second)
        ])
    }
}
