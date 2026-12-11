import Foundation
import OpenRideCore
import Security

/// Hardware-backed iOS Keychain storage for vehicle credentials and cloud sessions.
public final class KeychainStore {
    public static let shared = KeychainStore()

    private let credentialsService = "org.openride.ios.vehicle-credentials"
    private let cloudSessionService = "org.openride.ios.cloud-sessions"
    private let deviceService = "org.openride.ios.device-identity"

    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init() {}

    // MARK: - Vehicle Credentials

    public func saveCredentials(_ credentials: VehicleCredentials, for vehicleId: String) throws {
        let data = try encoder.encode(credentials)
        try writeItem(service: credentialsService, account: vehicleId.uppercased(), data: data)
    }

    public func readCredentials(for vehicleId: String) -> VehicleCredentials? {
        guard let data = readItem(service: credentialsService, account: vehicleId.uppercased()) else {
            return nil
        }
        return try? decoder.decode(VehicleCredentials.self, from: data)
    }

    public func hasCredentials(for vehicleId: String) -> Bool {
        readCredentials(for: vehicleId) != nil
    }

    public func deleteCredentials(for vehicleId: String) {
        deleteItem(service: credentialsService, account: vehicleId.uppercased())
    }

    // MARK: - Cloud Sessions

    public func saveCloudSession(_ session: [String: String], for brand: VehicleBrand) throws {
        let data = try encoder.encode(session)
        try writeItem(service: cloudSessionService, account: brand.rawValue, data: data)
    }

    public func readCloudSession(for brand: VehicleBrand) -> [String: String]? {
        guard let data = readItem(service: cloudSessionService, account: brand.rawValue) else {
            return nil
        }
        return try? decoder.decode([String: String].self, from: data)
    }

    public func deleteCloudSession(for brand: VehicleBrand) {
        deleteItem(service: cloudSessionService, account: brand.rawValue)
    }

    // MARK: - Stable Device Identifier

    public func deviceIdentifier() -> String {
        if let data = readItem(service: deviceService, account: "device_id"),
           let existing = String(data: data, encoding: .utf8),
           !existing.isEmpty {
            return existing
        }
        let generated = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        try? writeItem(service: deviceService, account: "device_id", data: Data(generated.utf8))
        return generated
    }

    // MARK: - Low-level Keychain Operations

    private func writeItem(service: String, account: String, data: Data) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)

        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock

        let status = SecItemAdd(addQuery as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw OpenRideError.invalidState("无法写入系统钥匙串（错误码 \(status)）")
        }
    }

    private func readItem(service: String, account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { return nil }
        return result as? Data
    }

    private func deleteItem(service: String, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}
