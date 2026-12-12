import Foundation

public enum CloudMacNormalizer {
    public static func normalizeMac(_ value: String) -> String? {
        let compact = value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: "-", with: "")
        guard compact.count == 12 else { return nil }
        let upper = compact.uppercased()
        guard upper.allSatisfy({ $0.isHexDigit }) else { return nil }
        guard !upper.allSatisfy({ $0 == "0" }), !upper.allSatisfy({ $0 == "F" }) else { return nil }
        var pairs: [String] = []
        var idx = upper.startIndex
        for _ in 0..<6 {
            let next = upper.index(idx, offsetBy: 2)
            pairs.append(String(upper[idx..<next]))
            idx = next
        }
        return pairs.joined(separator: ":")
    }

    public static func normalizeChinaPhone(_ raw: String) -> String {
        let digits = String(raw.filter { $0.isASCII && $0.isNumber })
        if digits.count == 13, digits.hasPrefix("861") {
            return String(digits.dropFirst(2))
        }
        return digits
    }

    public static func isValidChinaPhone(_ phone: String) -> Bool {
        let normalized = normalizeChinaPhone(phone)
        guard normalized.count == 11, normalized.first == "1" else { return false }
        return normalized.allSatisfy { $0.isASCII && $0.isNumber }
    }

    public static func maskedPhone(_ phone: String) -> String {
        guard phone.count == 11, phone.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            return "已登录账号"
        }
        return "\(phone.prefix(3))****\(phone.suffix(4))"
    }
}

/// SHA-1 sorted parameter signature used by AIMA IoT Cloud (`app.aimaiot.cn`).
public enum AimaCloudSigning {
    private static let secret = "doTVIzldF06eFQf0vBIinsZS3piuFEMJ"
    private static let alphabet = Array("1234567890qwertyuiopasdfghjklzxcvbnmQWERTYUIOPASDFGHJKLZXCVBNM")

    public static func nonce() -> String {
        var chars = [Character]()
        chars.reserveCapacity(20)
        let rand = OpenRideCrypto.randomBytes(count: 20)
        for byte in rand {
            chars.append(alphabet[Int(byte) % alphabet.count])
        }
        return String(chars)
    }

    public static func signedBody(
        path: String,
        data: [String: Any]? = nil,
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        nonce: String = nonce()
    ) throws -> [String: Any] {
        guard path.hasPrefix("/"), nowMs > 0, nonce.count == 20 else {
            throw OpenRideError.invalidArgument("Invalid AIMA signing arguments")
        }
        let afterFirst = path.index(after: path.startIndex)
        guard let slash = path[afterFirst...].firstIndex(of: "/") else {
            throw OpenRideError.invalidArgument("Invalid AIMA API path: \(path)")
        }

        var values: [String: Any] = data ?? [:]
        values.removeValue(forKey: "sign")
        values["timestamp"] = String(nowMs)
        values["nonce"] = nonce
        values["url"] = String(path[slash...])

        let sortedKeys = values.keys.sorted()
        var signingInput = secret
        for key in sortedKeys {
            guard let val = values[key] else { continue }
            if val is [String: Any] || val is [Any] { continue }
            signingInput.append(key)
            if val is NSNull {
                signingInput.append("null")
            } else if let boolVal = val as? Bool {
                signingInput.append(boolVal ? "true" : "false")
            } else {
                signingInput.append(String(describing: val))
            }
        }
        signingInput.append(secret)
        values["sign"] = OpenRideCrypto.sha1Hex(signingInput)
        return values
    }
}

/// AES-128-ECB gateway encryption used by Yadea IoT Cloud (`gw.yadeaiot.com.cn`).
public enum YadeaCloudGateway {
    public static let baseUrl = "https://gw.yadeaiot.com.cn/api/app/"
    public static let tokenListUrl = "https://gw.yadeaiot.com.cn/api2/app/iot-auth/ble/token-list"
    public static let appId = "0e7b1d094c7b4073b7c958edbbbc1115"
    public static let gatewayKey = "cIDJ9f05d1604703"

    public static func encryptPlaintext(_ plaintext: String) throws -> String {
        let keyData = Data(gatewayKey.utf8)
        let encrypted = try OpenRideCrypto.aesECB(data: Data(plaintext.utf8), key: keyData, encrypt: true)
        return encrypted.base64EncodedString()
    }

    public static func parameters(
        _ parameters: [String: Any],
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) throws -> [String: String] {
        guard nowMs > 0 else {
            throw OpenRideError.invalidArgument("Invalid gateway timestamp")
        }
        var payload = parameters
        payload["_gateway"] = "True"
        let jsonData = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        guard let jsonString = String(data: jsonData, encoding: .utf8) else {
            throw OpenRideError.cryptoFailure("Failed to serialize Yadea gateway JSON")
        }
        let plaintext = "gatewayTimestamp=\(nowMs)&json=\(jsonString)"
        let encrypted = try encryptPlaintext(plaintext)
        return [
            "gatewaySign": encrypted,
            "gatewayTimestamp": String(nowMs)
        ]
    }

    public static func decryptResponse(_ raw: String) throws -> [String: Any] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let decodedString: String
        if trimmed.contains("%"), let unescaped = trimmed.removingPercentEncoding {
            decodedString = unescaped
        } else {
            decodedString = trimmed
        }
        guard decodedString.count <= 2 * 1024 * 1024 else {
            throw OpenRideError.invalidArgument("雅迪网关响应过大")
        }
        let cleaned = decodedString.replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\r", with: "")
        guard let cipherData = Data(base64Encoded: cleaned) else {
            throw OpenRideError.cryptoFailure("雅迪响应 Base64 解码失败")
        }
        let plainData = try OpenRideCrypto.aesECB(data: cipherData, key: Data(gatewayKey.utf8), encrypt: false)
        guard let object = try JSONSerialization.jsonObject(with: plainData) as? [String: Any] else {
            throw OpenRideError.cryptoFailure("雅迪响应 JSON 格式无效")
        }
        return object
    }
}

/// 100% compatible with OpenRide Android JSON key import/export format.
public struct ExportedVehicleKey: Equatable, Sendable {
    public let formatVersion: Int
    public let vehicleName: String?
    public let bluetoothMac: String
    public let credentials: VehicleCredentials

    public init(formatVersion: Int = 1, vehicleName: String?, bluetoothMac: String, credentials: VehicleCredentials) {
        self.formatVersion = formatVersion
        self.vehicleName = vehicleName
        self.bluetoothMac = bluetoothMac
        self.credentials = credentials
    }
}

public enum VehicleKeyCodec {
    public static func parse(json: String, expectedMac: String? = nil) throws -> ExportedVehicleKey {
        guard (1...8192).contains(json.utf8.count) else {
            throw OpenRideError.invalidArgument("车辆钥匙文件过大或为空（最大 8 KiB）")
        }
        guard let data = json.data(using: .utf8),
              let dict = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw OpenRideError.invalidArgument("钥匙文件不是有效的 JSON 格式")
        }

        let rawMac = (dict["bluetoothMac"] as? String) ?? ""
        guard let normalizedMac = CloudMacNormalizer.normalizeMac(rawMac) else {
            throw OpenRideError.invalidArgument("钥匙文件缺少有效的车辆蓝牙地址（bluetoothMac）")
        }
        if let expectedMac, let expectedNormalized = CloudMacNormalizer.normalizeMac(expectedMac),
           expectedNormalized != normalizedMac {
            throw OpenRideError.invalidArgument("钥匙文件中的蓝牙地址与当前车辆不同")
        }

        let rawProto = (dict["protocol"] as? String) ?? (dict["type"] as? String) ?? ""
        guard let proto = VehicleProtocol.parse(rawProto) else {
            throw OpenRideError.invalidArgument("无法识别车辆协议类型：\(rawProto)")
        }

        let rawUser = ((dict["userId"] as? String) ?? (dict["uuid"] as? String) ?? "")
            .replacingOccurrences(of: "-", with: "")
        let rawKey = (dict["bluetoothKey"] as? String) ?? (dict["ownerToken"] as? String) ?? ""
        let k0 = (dict["k0"] as? String).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || $0 == "null" ? nil : $0 }
        let k1 = (dict["k1"] as? String).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || $0 == "null" ? nil : $0 }

        let bindingType: Int
        if let rawBinding = dict["bindingType"] {
            guard let intVal = rawBinding as? Int, (0...7).contains(intVal) else {
                throw OpenRideError.invalidArgument("无法识别雅迪绑定类型")
            }
            bindingType = intVal
        } else {
            bindingType = 1
        }

        let credentials = try VehicleCredentials(
            protocol: proto,
            userId: rawUser,
            bluetoothKey: rawKey,
            k0: k0,
            k1: k1,
            bindingType: bindingType
        )
        return ExportedVehicleKey(
            formatVersion: (dict["formatVersion"] as? Int) ?? 1,
            vehicleName: dict["vehicleName"] as? String,
            bluetoothMac: normalizedMac,
            credentials: credentials
        )
    }

    public static func exportJSON(mac: String, vehicleName: String, credentials: VehicleCredentials) throws -> String {
        var obj: [String: Any] = [
            "formatVersion": 1,
            "vehicleName": vehicleName,
            "bluetoothMac": mac.uppercased(),
            "protocol": credentials.vehicleProtocol.rawValue,
            "userId": credentials.userId,
            "bluetoothKey": credentials.bluetoothKey,
            "bindingType": credentials.bindingType
        ]
        if let k0 = credentials.k0 { obj["k0"] = k0 }
        if let k1 = credentials.k1 { obj["k1"] = k1 }
        let data = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])
        guard let text = String(data: data, encoding: .utf8) else {
            throw OpenRideError.cryptoFailure("无法序列化钥匙文件")
        }
        return text
    }
}
