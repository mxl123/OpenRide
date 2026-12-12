import Foundation
import OpenRideCore
import UIKit

public enum CloudClientError: LocalizedError {
    case failure(message: String, requiresLogin: Bool = false, retryAfterSeconds: Int? = nil)
    case captchaRequired(CloudCaptchaChallenge)

    public var errorDescription: String? {
        switch self {
        case .failure(let message, _, _): return message
        case .captchaRequired: return "请先完成安全验证"
        }
    }

    public var requiresLogin: Bool {
        if case .failure(_, let login, _) = self { return login }
        return false
    }

    public var retryAfterSeconds: Int? {
        if case .failure(_, _, let seconds) = self { return seconds }
        return nil
    }
}

public protocol VehicleCloudService {
    var brand: VehicleBrand { get }
    var smsRetrySeconds: Int { get }
    func sendCode(phone: String) async throws
    func sendRegistrationCode(phone: String) async throws
    func login(phone: String, code: String) async throws -> [String: String]
    func register(phone: String, code: String, password: String) async throws -> [String: String]?
    func verifyCaptcha(challenge: CloudCaptchaChallenge, verifyParam: String) async throws -> Bool
    func fetchVehicles(session: inout [String: String], refresh: Bool) async throws -> [CloudVehicleGrant]
    func prepareBinding(session: inout [String: String], code: String) async throws -> CloudBindingPlan
    func completeBinding(session: inout [String: String], plan: CloudBindingPlan, credentials: VehicleCredentials?) async throws
}

// MARK: - AIMA Cloud Client

public final class AimaCloudClient: VehicleCloudService {
    public let brand: VehicleBrand = .aima
    public private(set) var smsRetrySeconds: Int = 60

    private let session: URLSession
    private let existingProtocol: (String) -> VehicleProtocol?

    public init(
        urlSession: URLSession = .shared,
        existingProtocol: @escaping (String) -> VehicleProtocol? = { _ in nil }
    ) {
        self.session = urlSession
        self.existingProtocol = existingProtocol
    }

    public func sendCode(phone: String) async throws {
        try await sendSms(phone: phone, type: "2")
    }

    public func sendRegistrationCode(phone: String) async throws {
        try await sendSms(phone: phone, type: "1")
    }

    private func sendSms(phone: String, type: String) async throws {
        let normalizedPhone = CloudMacNormalizer.normalizeChinaPhone(phone)
        guard CloudMacNormalizer.isValidChinaPhone(normalizedPhone) else {
            throw CloudClientError.failure(message: "请输入正确的中国大陆手机号码")
        }
        var dummySession: [String: String]? = nil
        let data = try await request(path: "/user/appUser/sendSmsCode", body: ["mobile": normalizedPhone, "type": type], session: &dummySession)
        if let dict = data as? [String: Any] {
            let delay = max(0, min(3600, (dict["buttonLockedRemainingSeconds"] as? Int) ?? 0))
            if let ok = dict["result"] as? Bool, !ok {
                let msg = stringValue(dict["message"]) ?? "无法发送验证码，请稍后重试"
                throw CloudClientError.failure(message: String(msg.prefix(200)), retryAfterSeconds: delay > 0 ? delay : nil)
            }
            smsRetrySeconds = delay > 0 ? delay : 60
        }
    }

    public func login(phone: String, code: String) async throws -> [String: String] {
        let normalizedPhone = CloudMacNormalizer.normalizeChinaPhone(phone)
        let trimmedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard CloudMacNormalizer.isValidChinaPhone(normalizedPhone) else {
            throw CloudClientError.failure(message: "请输入正确的中国大陆手机号码")
        }
        guard !trimmedCode.isEmpty else {
            throw CloudClientError.failure(message: "请输入短信验证码")
        }
        var dummySession: [String: String]? = nil
        guard let data = try await request(
            path: "/user/appUser/ssoLoginBySms",
            body: ["mobile": normalizedPhone, "smsCode": trimmedCode],
            session: &dummySession
        ) as? [String: Any],
              let token = stringValue(data["accessToken"]) else {
            throw CloudClientError.failure(message: "登录响应缺少授权信息，请重试")
        }
        var result: [String: String] = ["accessToken": token, "phone": normalizedPhone]
        for key in ["refreshToken", "userId", "uuid"] {
            if let val = stringValue(data[key]) { result[key] = val }
        }
        return result
    }

    public func register(phone: String, code: String, password: String) async throws -> [String: String]? {
        let normalizedPhone = CloudMacNormalizer.normalizeChinaPhone(phone)
        let trimmedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard CloudMacNormalizer.isValidChinaPhone(normalizedPhone) else {
            throw CloudClientError.failure(message: "请输入正确的中国大陆手机号码")
        }
        guard !trimmedCode.isEmpty else {
            throw CloudClientError.failure(message: "请输入短信验证码")
        }
        guard !password.isEmpty, password.count <= 128 else {
            throw CloudClientError.failure(message: "请输入有效的密码")
        }
        var dummySession: [String: String]? = nil
        let digest = OpenRideCrypto.md5Hex(password)
        let result = try await request(
            path: "/user/appUser/registration",
            body: ["mobile": normalizedPhone, "smsCode": trimmedCode, "password": digest],
            session: &dummySession
        )
        if let ok = result as? Bool, !ok {
            throw CloudClientError.failure(message: "注册未完成，请检查验证码后重试")
        }
        return nil
    }

    public func verifyCaptcha(challenge: CloudCaptchaChallenge, verifyParam: String) async throws -> Bool {
        false
    }

    public func fetchVehicles(session: inout [String: String], refresh: Bool) async throws -> [CloudVehicleGrant] {
        var optSession: [String: String]? = session
        let rawList = try await request(path: "/veh/userVehicleRelation/myVehicleList", body: nil, session: &optSession)
        if let updated = optSession { session = updated }

        guard let list = rawList as? [[String: Any]] else {
            throw CloudClientError.failure(message: "车辆列表响应不完整")
        }
        guard list.count <= 200 else {
            throw CloudClientError.failure(message: "账号下的车辆数量超过处理上限")
        }

        var grants: [CloudVehicleGrant] = []
        for (index, vehicle) in list.enumerated() {
            let mac = CloudMacNormalizer.normalizeMac(stringValue(vehicle["bluetoothMac"]) ?? "")
            let id = stringValue(vehicle["id"]) ?? mac ?? "vehicle-\(index)"
            let name = stringValue(vehicle["vehicleNick"])
                ?? stringValue(vehicle["bluetoothName"])
                ?? stringValue(vehicle["vehicleType"])
                ?? "爱玛车辆"

            guard let address = mac else {
                grants.append(CloudVehicleGrant(id: id, macAddress: "", name: name, credentials: nil, unavailableReason: "该车辆未提供有效的蓝牙地址", protocolOptions: [:]))
                continue
            }

            do {
                let grant = try await resolveGrant(vehicle: vehicle, session: &session, id: id, address: address, name: name)
                grants.append(grant)
            } catch let error as CloudClientError {
                if error.requiresLogin { throw error }
                grants.append(CloudVehicleGrant(id: id, macAddress: address, name: name, credentials: nil, unavailableReason: error.localizedDescription, protocolOptions: [:]))
            } catch {
                grants.append(CloudVehicleGrant(id: id, macAddress: address, name: name, credentials: nil, unavailableReason: "车辆返回的蓝牙授权数据格式无效", protocolOptions: [:]))
            }
        }
        return grants
    }

    private func resolveGrant(
        vehicle: [String: Any],
        session: inout [String: String],
        id: String,
        address: String,
        name: String
    ) async throws -> CloudVehicleGrant {
        if let key = stringValue(vehicle["bluetoothKey"]) {
            let uuid = (stringValue(vehicle["uuid"]) ?? "").replacingOccurrences(of: "-", with: "")
            var options: [VehicleProtocol: VehicleCredentials] = [:]
            if key.count == 32 && key.allSatisfy({ $0.isHexDigit }) {
                options[.standard] = try VehicleCredentials(protocol: .standard, k1: key)
                options[.standard21] = try VehicleCredentials(protocol: .standard21, k1: key)
            }
            if uuid.utf8.count == 32 && (16...128).contains(key.utf8.count) {
                for proto in [VehicleProtocol.v1, .v2, .v3Bind] {
                    options[proto] = try VehicleCredentials(protocol: proto, userId: uuid, bluetoothKey: key)
                }
            }
            guard !options.isEmpty else {
                throw CloudClientError.failure(message: "车辆返回的钥匙格式无法识别")
            }
            let known = existingProtocol(address)
            let selected = known.flatMap { options[$0] } ?? options[.standard] ?? options.values.first
            return CloudVehicleGrant(id: id, macAddress: address, name: name, credentials: selected, unavailableReason: nil, protocolOptions: options)
        }

        guard let cdKey = stringValue(vehicle["cdKey"]) else {
            throw CloudClientError.failure(message: "云端尚未提供该车辆的蓝牙钥匙")
        }
        var optSession: [String: String]? = session
        let rawData = try await request(
            path: "/veh/vehicle/checkVehicleCode",
            body: ["vehicleCode": cdKey],
            session: &optSession,
            extraHeaders: ["cdKey": cdKey]
        )
        if let updated = optSession { session = updated }

        guard let data = rawData as? [String: Any],
              let bluetooth = data["bluetoothInfo"] as? [String: Any] else {
            throw CloudClientError.failure(message: "云端未返回蓝牙授权信息")
        }
        let returnedMac = CloudMacNormalizer.normalizeMac(stringValue(bluetooth["bluetoothBle"]) ?? "")
            ?? (data["vehicleInfo"] as? [String: Any]).flatMap { CloudMacNormalizer.normalizeMac(stringValue($0["bluetoothMac"]) ?? "") }
        if let returnedMac, returnedMac != address {
            throw CloudClientError.failure(message: "云端返回的车辆地址与所选车辆不一致")
        }
        if let k0 = stringValue(bluetooth["bluetoothSecretK0"]) {
            let options: [VehicleProtocol: VehicleCredentials] = [
                .standard: try VehicleCredentials(protocol: .standard, k0: k0),
                .standard21: try VehicleCredentials(protocol: .standard21, k0: k0)
            ]
            let selected = existingProtocol(address).flatMap { options[$0] } ?? options[.standard]
            return CloudVehicleGrant(id: id, macAddress: address, name: name, credentials: selected, unavailableReason: nil, protocolOptions: options)
        }
        if let legacy = stringValue(bluetooth["secretKey"]) {
            var copy = vehicle
            copy["bluetoothKey"] = legacy
            return try await resolveGrant(vehicle: copy, session: &session, id: id, address: address, name: name)
        }
        throw CloudClientError.failure(message: "云端尚未提供该车辆的初始钥匙")
    }

    public func prepareBinding(session: inout [String: String], code: String) async throws -> CloudBindingPlan {
        var optSession: [String: String]? = session
        let rawData = try await request(
            path: "/veh/vehicle/checkVehicleCode",
            body: ["vehicleCode": code],
            session: &optSession,
            extraHeaders: ["cdKey": code]
        )
        if let updated = optSession { session = updated }
        guard let data = rawData as? [String: Any],
              let vehicle = data["vehicleInfo"] as? [String: Any] else {
            throw CloudClientError.failure(message: "云端未返回车辆信息")
        }
        let bluetooth = data["bluetoothInfo"] as? [String: Any]
        let address = CloudMacNormalizer.normalizeMac(stringValue(bluetooth?["bluetoothBle"]) ?? "")
            ?? CloudMacNormalizer.normalizeMac(stringValue(vehicle["bluetoothMac"]) ?? "")
            ?? ""
        let name = stringValue(bluetooth?["bluetoothName"]) ?? stringValue(vehicle["vehicleType"]) ?? "爱玛新车辆"
        let k0 = stringValue(bluetooth?["bluetoothSecretK0"])
        let credentials: VehicleCredentials?
        if let k0 {
            guard !address.isEmpty else { throw CloudClientError.failure(message: "云端未返回有效的车辆蓝牙地址") }
            guard k0.count == 32 && k0.allSatisfy({ $0.isHexDigit }) else {
                throw CloudClientError.failure(message: "云端返回的出厂密钥格式无效")
            }
            let proto: VehicleProtocol = existingProtocol(address).flatMap { ($0 == .standard || $0 == .standard21) ? $0 : nil } ?? .standard
            credentials = try VehicleCredentials(protocol: proto, k0: k0)
        } else {
            if !address.isEmpty {
                throw CloudClientError.failure(message: "云端未提供该车型首次蓝牙配对所需的出厂密钥")
            }
            credentials = nil
        }
        return CloudBindingPlan(
            code: code,
            macAddress: address,
            name: name,
            credentials: credentials,
            vin: stringValue(vehicle["vinCode"]),
            evcuType: stringValue(data["evcuType"]),
            requiresAdvertisementVerification: false
        )
    }

    public func completeBinding(session: inout [String: String], plan: CloudBindingPlan, credentials: VehicleCredentials?) async throws {
        var optSession: [String: String]? = session
        var body: [String: Any] = ["vehicleCode": plan.code]
        let result: Any?
        if plan.credentials != nil {
            guard let k1 = credentials?.k1 else {
                throw CloudClientError.failure(message: "车辆尚未完成车主钥匙配对")
            }
            body["bluetoothSecretK1"] = k1
            body["lat"] = NSNull()
            body["lng"] = NSNull()
            body["country"] = ""
            body["province"] = ""
            body["city"] = ""
            if plan.evcuType == "30" { body["evcuType"] = "30" }
            result = try await request(path: "/veh/vehicle/bindVehicle", body: body, session: &optSession, extraHeaders: ["cdKey": plan.code])
        } else {
            guard let vin = plan.vin else {
                throw CloudClientError.failure(message: "该车辆未提供首次绑定所需的车架号")
            }
            _ = try await request(path: "/veh/vehicle/getBluetoothSecretkey", body: ["vinCode": vin], session: &optSession)
            result = try await request(path: "/veh/vehicle/bind2", body: body, session: &optSession)
        }
        if let updated = optSession { session = updated }
        if let ok = result as? Bool, !ok {
            throw CloudClientError.failure(message: "车辆绑定未完成，请检查车辆状态后重试")
        }
    }

    private func request(
        path: String,
        body: [String: Any]?,
        session: inout [String: String]?,
        extraHeaders: [String: String] = [:],
        allowRetry: Bool = true
    ) async throws -> Any? {
        guard let url = URL(string: "https://app.aimaiot.cn" + path) else {
            throw CloudClientError.failure(message: "无效的服务地址")
        }
        let signed = try AimaCloudSigning.signedBody(path: path, data: body)
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue("0", forHTTPHeaderField: "brandType")
        req.setValue("IOS", forHTTPHeaderField: "deviceType")
        req.setValue("ios", forHTTPHeaderField: "platformId")
        req.setValue("5.9.6", forHTTPHeaderField: "currentVersion")
        req.setValue("iPhone", forHTTPHeaderField: "model")
        req.setValue("Apple", forHTTPHeaderField: "manufacturer")
        req.setValue(await UIDevice.current.systemVersion, forHTTPHeaderField: "sysVersion")
        req.setValue("", forHTTPHeaderField: "UUID")
        req.setValue("OpenRide-iOS/0.7.1", forHTTPHeaderField: "User-Agent")
        if let token = session?["accessToken"] {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        for (k, v) in extraHeaders {
            req.setValue(v, forHTTPHeaderField: k)
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: signed)

        let (data, response) = try await self.session.data(for: req)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let code = stringValue(json["code"]).flatMap { Int($0) }

        if allowRetry, var currentSession = session, path != "/user/appUser/refreshToken",
           (statusCode == 401 || code == 401), let refresh = currentSession["refreshToken"] {
            try await refreshSession(&currentSession, refreshToken: refresh)
            session = currentSession
            return try await request(path: path, body: body, session: &session, extraHeaders: extraHeaders, allowRetry: false)
        }

        let success: Bool
        if let resultBool = json["result"] as? Bool {
            success = resultBool
        } else {
            success = (code == 0 || code == 200)
        }

        guard (200...299).contains(statusCode) && success else {
            let msg = stringValue(json["message"]) ?? "爱玛服务暂时不可用（HTTP \(statusCode)）"
            let needsLogin = (statusCode == 401 || statusCode == 403 || code == 401 || code == 403)
            throw CloudClientError.failure(message: String(msg.prefix(200)), requiresLogin: needsLogin)
        }
        let payload = json["data"]
        return payload is NSNull ? nil : payload
    }

    private func refreshSession(_ session: inout [String: String], refreshToken: String) async throws {
        var optSession: [String: String]? = session
        guard let data = try await request(
            path: "/user/appUser/refreshToken",
            body: ["refreshToken": refreshToken],
            session: &optSession,
            allowRetry: false
        ) as? [String: Any],
              let token = stringValue(data["accessToken"]) else {
            throw CloudClientError.failure(message: "登录已过期，请重新登录", requiresLogin: true)
        }
        session["accessToken"] = token
        for key in ["refreshToken", "uuid", "userId"] {
            if let val = stringValue(data[key]) { session[key] = val }
        }
    }
}

// MARK: - Yadea Cloud Client

public final class YadeaCloudClient: VehicleCloudService {
    public let brand: VehicleBrand = .yadea
    public let smsRetrySeconds: Int = 60

    private let deviceId: String
    private let session: URLSession
    private let existingProtocol: (String) -> VehicleProtocol?

    private var needsCaptcha = false
    private var captchaAccepted = false
    private var activeCaptcha: CloudCaptchaChallenge?

    public init(
        deviceId: String,
        urlSession: URLSession = .shared,
        existingProtocol: @escaping (String) -> VehicleProtocol? = { _ in nil }
    ) {
        self.deviceId = deviceId
        self.session = urlSession
        self.existingProtocol = existingProtocol
    }

    public func sendCode(phone: String) async throws {
        let normalizedPhone = CloudMacNormalizer.normalizeChinaPhone(phone)
        guard CloudMacNormalizer.isValidChinaPhone(normalizedPhone) else {
            throw CloudClientError.failure(message: "请输入正确的中国大陆手机号码")
        }
        if needsCaptcha && !captchaAccepted {
            let challenge = CloudCaptchaChallenge(brand: .yadea)
            activeCaptcha = challenge
            throw CloudClientError.captchaRequired(challenge)
        }
        captchaAccepted = false
        _ = try await request(path: "user/sendCode", parameters: ["mobile": normalizedPhone, "sendCode": 1], session: nil)
        needsCaptcha = true
    }

    public func sendRegistrationCode(phone: String) async throws {
        try await sendCode(phone: phone)
    }

    public func verifyCaptcha(challenge: CloudCaptchaChallenge, verifyParam: String) async throws -> Bool {
        guard challenge.id == activeCaptcha?.id else {
            throw CloudClientError.failure(message: "验证已过期，请重新获取验证码")
        }
        guard let data = try await request(
            path: "tools/captcha/verify",
            parameters: ["captchaVerifyParam": verifyParam],
            session: nil
        ) as? [String: Any] else {
            throw CloudClientError.failure(message: "安全验证响应不完整")
        }
        let accepted = (data["verifyResult"] as? Bool) ?? false
        if accepted {
            captchaAccepted = true
            activeCaptcha = nil
        }
        return accepted
    }

    public func login(phone: String, code: String) async throws -> [String: String] {
        try await authenticate(phone: phone, code: code, password: nil)
    }

    public func register(phone: String, code: String, password: String) async throws -> [String: String]? {
        guard !password.isEmpty, password.count <= 128 else {
            throw CloudClientError.failure(message: "请输入有效的密码")
        }
        return try await authenticate(phone: phone, code: code, password: password)
    }

    private func authenticate(phone: String, code: String, password: String?) async throws -> [String: String] {
        let normalizedPhone = CloudMacNormalizer.normalizeChinaPhone(phone)
        let trimmedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard CloudMacNormalizer.isValidChinaPhone(normalizedPhone) else {
            throw CloudClientError.failure(message: "请输入正确的中国大陆手机号码")
        }
        guard !trimmedCode.isEmpty else {
            throw CloudClientError.failure(message: "请输入短信验证码")
        }
        let params: [String: Any] = [
            "mobile": normalizedPhone,
            "code": trimmedCode,
            "loginAppType": 1,
            "password": password ?? NSNull(),
            "registrationId": "",
            "oppoPushId": ""
        ]
        guard let data = try await request(path: "user/loginBySms", parameters: params, session: nil) as? [String: Any],
              let token = stringValue(data["token"]) else {
            throw CloudClientError.failure(message: "登录响应缺少授权信息，请重试")
        }
        var result: [String: String] = ["token": token, "phone": normalizedPhone]
        for key in ["userId", "tokenExpire"] {
            if let val = stringValue(data[key]) { result[key] = val }
        }
        if let idVal = stringValue(data["id"]) {
            result["userId"] = idVal
        }
        return result
    }

    public func fetchVehicles(session: inout [String: String], refresh: Bool) async throws -> [CloudVehicleGrant] {
        var allVehicles: [[String: Any]] = []
        var page = 1
        while true {
            guard page <= 20 else {
                throw CloudClientError.failure(message: "账号下的车辆数量超过处理上限")
            }
            guard let data = try await request(
                path: "userBike/queryBindingBikePage",
                parameters: ["current": page, "size": 10],
                session: session,
                method: "GET"
            ) as? [String: Any],
                  let records = data["records"] as? [[String: Any]] else {
                throw CloudClientError.failure(message: "车辆列表响应不完整")
            }
            allVehicles.append(contentsOf: records)
            guard allVehicles.count <= 200 else {
                throw CloudClientError.failure(message: "账号下的车辆数量超过处理上限")
            }
            let pages = (data["pages"] as? Int) ?? page
            if records.count < 10 || page >= pages { break }
            page += 1
        }

        let batchTokens = refresh ? [:] : (try await fetchBatchTokens(vehicles: allVehicles, session: session))
        var seenIds = Set<String>()
        var grants: [CloudVehicleGrant] = []

        for (index, vehicle) in allVehicles.enumerated() {
            let mac = CloudMacNormalizer.normalizeMac(stringValue(vehicle["mac"]) ?? "")
            let vin = stringValue(vehicle["vin"]) ?? ""
            let id = !vin.isEmpty ? vin : (mac ?? "vehicle-\(index)")
            guard seenIds.insert(id).inserted else { continue }
            let name = stringValue(vehicle["bikeNickName"])
                ?? stringValue(vehicle["modelName"])
                ?? stringValue(vehicle["bluetoothName"])
                ?? "雅迪车辆"

            guard let address = mac else {
                grants.append(CloudVehicleGrant(id: id, macAddress: "", name: name, credentials: nil, unavailableReason: "该车辆未提供有效的蓝牙地址", protocolOptions: [:]))
                continue
            }

            let known = existingProtocol(address)
            var options: [VehicleProtocol: VehicleCredentials] = [
                .yadeaClassic: try VehicleCredentials(protocol: .yadeaClassic),
                .yadeaScooter: try VehicleCredentials(protocol: .yadeaScooter)
            ]
            var unavailable: String?
            if refresh || known == nil || options[known!] == nil {
                do {
                    let token: String?
                    if let cached = batchTokens[address] {
                        token = cached
                    } else {
                        token = try await fetchIndividualToken(session: session, vin: vin, address: address, refresh: refresh)
                    }
                    guard let token, token.count == 32 && token.allSatisfy({ $0.isHexDigit }) else {
                        throw CloudClientError.failure(message: "云端未提供当前协议可用的车主令牌")
                    }
                    options[.yadeaTtp] = try VehicleCredentials(protocol: .yadeaTtp, bluetoothKey: token)
                    options[.yadeaScooterTtp] = try VehicleCredentials(protocol: .yadeaScooterTtp, bluetoothKey: token)
                } catch let error as CloudClientError {
                    if error.requiresLogin { throw error }
                    unavailable = error.localizedDescription
                }
            }
            let selected = known.flatMap { options[$0] } ?? options[.yadeaTtp]
            grants.append(CloudVehicleGrant(
                id: id,
                macAddress: address,
                name: name,
                credentials: selected,
                unavailableReason: selected == nil ? (unavailable ?? "请选择车辆使用的蓝牙协议") : nil,
                protocolOptions: options
            ))
        }
        return grants
    }

    private func fetchBatchTokens(vehicles: [[String: Any]], session: [String: String]) async throws -> [String: String] {
        var seen = Set<String>()
        var requested: [(String, String)] = []
        for vehicle in vehicles {
            guard let mac = CloudMacNormalizer.normalizeMac(stringValue(vehicle["mac"]) ?? ""),
                  seen.insert(mac).inserted else { continue }
            if let existing = existingProtocol(mac), existing == .yadeaClassic || existing == .yadeaScooter {
                continue
            }
            requested.append((mac, stringValue(vehicle["vin"]) ?? ""))
        }
        guard !requested.isEmpty, let url = URL(string: YadeaCloudGateway.tokenListUrl) else { return [:] }

        do {
            let bodyArray = requested.map { mac, vin in
                ["version": "1", "vin": vin, "mac": mac, "refreshToken": "0"]
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 15
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            for (k, v) in headers(session: session) { req.setValue(v, forHTTPHeaderField: k) }
            req.httpBody = try JSONSerialization.data(withJSONObject: bodyArray)

            let (data, response) = try await self.session.data(for: req)
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            let decoded = try parseGatewayResponse(data: data, statusCode: statusCode)
            guard let items = decoded as? [[String: Any]] else { return [:] }
            var tokens: [String: String] = [:]
            for item in items {
                guard let mac = CloudMacNormalizer.normalizeMac(stringValue(item["mac"]) ?? ""),
                      let token = stringValue(item["dkInfo"]) else { continue }
                tokens[mac] = token
            }
            return tokens
        } catch let error as CloudClientError {
            if error.requiresLogin { throw error }
            return [:]
        } catch {
            return [:]
        }
    }

    private func fetchIndividualToken(session: [String: String], vin: String, address: String, refresh: Bool) async throws -> String? {
        guard let data = try await request(
            path: "iot-auth/ble/token",
            parameters: ["vin": vin, "mac": address, "version": "1", "refreshToken": refresh ? "1" : "0"],
            session: session
        ) as? [String: Any] else {
            throw CloudClientError.failure(message: "车辆授权响应不完整")
        }
        return stringValue(data["dkInfo"])
    }

    public func prepareBinding(session: inout [String: String], code: String) async throws -> CloudBindingPlan {
        guard let address = CloudMacNormalizer.normalizeMac(code) else {
            throw CloudClientError.failure(message: "请输入车辆蓝牙地址，例如 AA:BB:CC:DD:EE:FF")
        }
        guard let userId = session["userId"], let uid = Int64(userId), uid > 0 else {
            throw CloudClientError.failure(message: "请重新登录雅迪账号以获取首次绑定权限", requiresLogin: true)
        }
        guard let list = try await request(
            path: "userBike/queryBikeInfoByMac",
            parameters: ["macs": [address]],
            session: session
        ) as? [[String: Any]] else {
            throw CloudClientError.failure(message: "车辆查询响应不完整")
        }
        let matches = list.filter { CloudMacNormalizer.normalizeMac(stringValue($0["mac"]) ?? "") == address }
        guard matches.count == 1, let vehicle = matches.first else {
            throw CloudClientError.failure(message: "未查询到唯一匹配的车辆，请检查蓝牙地址")
        }
        guard (vehicle["bindFlag"] as? Int) == 0 else {
            throw CloudClientError.failure(message: "该车辆暂不可绑定，请检查账号归属和车辆状态")
        }
        guard let vin = stringValue(vehicle["vin"]) else {
            throw CloudClientError.failure(message: "云端未返回车辆车架号")
        }
        let category = (vehicle["vehicleCategory"] as? Int) ?? 2
        let typeCode = stringValue(vehicle["typeCode"]) ?? ""
        if category == 4 {
            throw CloudClientError.failure(message: "此设备为拉杆箱，请在雅迪官方应用中完成绑定")
        }
        if typeCode == "X1" {
            throw CloudClientError.failure(message: "此车型需要专用的首次验证，请在雅迪官方应用中完成绑定")
        }
        let name = stringValue(vehicle["modelName"]) ?? stringValue(vehicle["blueName"]) ?? "雅迪新车辆"
        return CloudBindingPlan(
            code: address,
            macAddress: address,
            name: name,
            credentials: nil,
            vin: vin,
            evcuType: nil,
            requiresAdvertisementVerification: category != 1 && typeCode.lowercased() != "ebike"
        )
    }

    public func completeBinding(session: inout [String: String], plan: CloudBindingPlan, credentials: VehicleCredentials?) async throws {
        guard let userIdStr = session["userId"], let userId = Int64(userIdStr), userId > 0 else {
            throw CloudClientError.failure(message: "请重新登录雅迪账号", requiresLogin: true)
        }
        guard let vin = plan.vin else {
            throw CloudClientError.failure(message: "车辆信息已失效，请重新查询")
        }
        let result = try await request(
            path: "userBike/bluetoothBindVehicle",
            parameters: ["userId": userId, "vin": vin],
            session: session
        )
        let num = (result as? NSNumber)?.doubleValue
        guard num == 1.0 else {
            throw CloudClientError.failure(message: "车辆绑定未完成，请检查车辆状态后重试")
        }
    }

    private func request(
        path: String,
        parameters: [String: Any],
        session: [String: String]?,
        method: String = "POST"
    ) async throws -> Any? {
        let encrypted = try YadeaCloudGateway.parameters(parameters)
        var components = URLComponents(string: YadeaCloudGateway.baseUrl + path)
        if method == "GET" {
            components?.queryItems = encrypted.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = components?.url else {
            throw CloudClientError.failure(message: "无效的雅迪服务地址")
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 15
        for (k, v) in headers(session: session) {
            req.setValue(v, forHTTPHeaderField: k)
        }
        if method == "POST" {
            req.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
            let formBody = encrypted.map { k, v in
                "\(formEncode(k))=\(formEncode(v))"
            }.joined(separator: "&")
            req.httpBody = Data(formBody.utf8)
        }

        let (data, response) = try await self.session.data(for: req)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        return try parseGatewayResponse(data: data, statusCode: statusCode)
    }

    private func headers(session: [String: String]?) -> [String: String] {
        var values: [String: String] = [
            "req-id": UUID().uuidString,
            "gatewayAppId": YadeaCloudConfiguration.appId,
            "request-agent": "2",
            "loginId": deviceId,
            "deviceId": deviceId,
            "os": "ios",
            "app-version": "8.8.14",
            "device-brand": "Apple",
            "User-Agent": "OpenRide-iOS/0.7.1"
        ]
        if let token = session?["token"] {
            values["Authorization"] = "Bearer \(token)"
        }
        return values
    }

    private func parseGatewayResponse(data: Data, statusCode: Int) throws -> Any? {
        if statusCode == 401 || statusCode == 403 {
            throw CloudClientError.failure(message: "登录已过期，请重新登录", requiresLogin: true)
        }
        let body: [String: Any]
        if let direct = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            body = direct
        } else if let raw = String(data: data, encoding: .utf8) {
            body = try YadeaCloudGateway.decryptResponse(raw)
        } else {
            throw CloudClientError.failure(message: "雅迪服务返回的数据无法读取，请稍后重试")
        }

        let code = stringValue(body["code"])
        let success: Bool
        if let boolVal = body["success"] as? Bool {
            success = boolVal
        } else {
            success = code == "0" || code == "200" || code == "000000"
        }

        guard (200...299).contains(statusCode) && success else {
            let msg = stringValue(body["msg"]) ?? "雅迪服务暂时不可用（HTTP \(statusCode)）"
            let expiredCodes: Set<String> = ["401", "403", "101000", "100995", "100996"]
            let needsLogin = (statusCode == 401 || statusCode == 403) || (code.map { expiredCodes.contains($0) } ?? false)
            throw CloudClientError.failure(message: String(msg.prefix(200)), requiresLogin: needsLogin)
        }
        let payload = body["data"]
        return payload is NSNull ? nil : payload
    }

    private func formEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

private enum YadeaCloudConfiguration {
    static let appId = YadeaCloudGateway.appId
}

private func stringValue(_ raw: Any?) -> String? {
    guard let raw, !(raw is NSNull) else { return nil }
    let text = String(describing: raw).trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? nil : text
}
