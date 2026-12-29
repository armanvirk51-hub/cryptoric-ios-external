import Combine
import Foundation
import Security
import UIKit

// MARK: - CryptoricAuth LicenseManager
// Direct License Key Verification + Heartbeat/Killswitch for CryptoricAuth v2 API
// Docs: https://cryptoricauthv2.alwaysdata.net/docs

@MainActor
final class LicenseManager: ObservableObject {

    // ─── CryptoricAuth v2 Credentials ───────────────────────────────────────
    private static let appID         = "6ad364c6f6a9424dff7e5ca2"
    private static let apiIdentifier = "f28812223d36ea4d"
    private static let apiSecret     = "c263bb77d1dd8b48864e59d51151eb947444df915b73e1b3af82cc95552a5b66"
    private static let apiBaseURL    = "https://cryptoricauthv2.alwaysdata.net/api/v1"
    private static let appVersion    = "2.4.9"
    private static let heartbeatIntervalSeconds: TimeInterval = 5.0
    // ────────────────────────────────────────────────────────────────────────

    @Published private(set) var expirationDate: Date?
    @Published private(set) var isActive  = false
    @Published private(set) var isBusy    = false
    @Published private(set) var message: String?
    @Published private(set) var contactOwner: String? = "https://discord.gg/j4RydbkY8b"
    @Published var rememberKey = true

    private let service          = "com.Cryptoric.external-ios.activation"
    private let keyAccount       = "license-key"
    private let activatedAccount = "license-activated"
    private let hwidAccount      = "device-hwid"

    private var sessionToken: String?
    private var heartbeatTask: Task<Void, Never>?
    nonisolated(unsafe) private var foregroundObserver: NSObjectProtocol?

    init() {
        let key = string(for: keyAccount) ?? UserDefaults.standard.string(forKey: "cryptoric_key")
        let isActivated = (string(for: activatedAccount) == "true") || UserDefaults.standard.bool(forKey: "cryptoric_activated")

        if let ts = UserDefaults.standard.object(forKey: "cryptoric_expiration_timestamp") as? Double, ts > 0 {
            expirationDate = Date(timeIntervalSince1970: ts)
        }

        if let key, !key.isEmpty, isActivated {
            isActive = true
        } else {
            isActive = false
        }

        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isActive else { return }
                if let token = self.sessionToken, !token.isEmpty {
                    await self.sendHeartbeat(sessionToken: token)
                } else {
                    self.beginLaunchSession()
                }
            }
        }
    }

    deinit {
        if let observer = foregroundObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    var hasRememberedKey: Bool {
        guard let stored = string(for: keyAccount) ?? UserDefaults.standard.string(forKey: "cryptoric_key") else { return false }
        return !stored.isEmpty
    }

    // Stable hardware identifier persisted in Keychain + UserDefaults
    private var persistentHWID: String {
        if let stored = string(for: hwidAccount), !stored.isEmpty {
            return stored
        }
        if let userDefaultsHwid = UserDefaults.standard.string(forKey: "cryptoric_hwid"), !userDefaultsHwid.isEmpty {
            save(userDefaultsHwid, for: hwidAccount)
            return userDefaultsHwid
        }
        let vendorId = UIDevice.current.identifierForVendor?.uuidString
        let newHwid = (vendorId != nil && !vendorId!.isEmpty) ? vendorId! : UUID().uuidString
        save(newHwid, for: hwidAccount)
        UserDefaults.standard.set(newHwid, forKey: "cryptoric_hwid")
        return newHwid
    }

    func formattedExpirationDate() -> String {
        guard let expirationDate else {
            return isActive ? "Lifetime License" : "No Expiry"
        }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: expirationDate)
    }

    func formattedTimeRemaining(currentDate: Date = Date()) -> String {
        guard let expirationDate else {
            return isActive ? "Unlimited / Lifetime" : "Inactive"
        }
        let interval = expirationDate.timeIntervalSince(currentDate)
        if interval <= 0 {
            return "Expired"
        }

        let totalSeconds = Int(interval)
        let days = totalSeconds / 86400
        let hours = (totalSeconds % 86400) / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60

        if days > 0 {
            return "\(days)d \(hours)h \(minutes)m \(seconds)s"
        } else if hours > 0 {
            return "\(hours)h \(minutes)m \(seconds)s"
        } else if minutes > 0 {
            return "\(minutes)m \(seconds)s"
        } else {
            return "\(seconds)s left"
        }
    }

    func beginLaunchSession() {
        guard let savedKey = rememberedKey(), !savedKey.isEmpty else {
            if isActive {
                deactivate()
            }
            return
        }

        // Re-verify remembered key with the CryptoricAuth server on launch
        isBusy = true
        Task {
            do {
                let result = try await verifyLicense(key: savedKey)
                if result.success {
                    // Check expiration date if present
                    if let expStr = result.expires {
                        parseAndSetExpiration(expStr)
                        if let exp = expirationDate, Date() > exp {
                            deactivate()
                            message = "License has expired"
                            isBusy = false
                            return
                        }
                    }
                    isActive = true
                    sessionToken = result.sessionToken
                    message  = result.message ?? "Activated successfully!"
                    persistActivation(key: savedKey)
                    startHeartbeat()
                    RemotePatchStore.sendKeyHeartbeat(key: savedKey, expiresAt: expirationDate, hwid: persistentHWID)
                } else {
                    // Key was deleted or invalidated on the server
                    deactivate()
                    message = result.message ?? "License key is invalid or has been revoked/deleted"
                }
            } catch {
                // If there is a network error, keep current state or notify
                message = "License check error: \(error.localizedDescription)"
            }
            isBusy = false
        }
    }

    func activate(key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines).filter { !$0.isNewline }
        guard !trimmed.isEmpty, !isBusy else { return }

        isBusy  = true
        message = "Verifying with CryptoricAuth..."

        Task {
            do {
                let result = try await verifyLicense(key: trimmed)

                if result.success {
                    // Check expiry if present
                    if let expStr = result.expires {
                        parseAndSetExpiration(expStr)
                        if let exp = expirationDate, Date() > exp {
                            deactivate()
                            message = "License has expired"
                            isBusy = false
                            return
                        }
                    }
                    isActive = true
                    sessionToken = result.sessionToken
                    message  = result.message ?? "Activated successfully!"
                    persistActivation(key: trimmed)
                    startHeartbeat()
                    RemotePatchStore.sendKeyHeartbeat(key: trimmed, expiresAt: expirationDate, hwid: persistentHWID)
                } else {
                    deactivate()
                    message  = result.message ?? "Invalid license key"
                }
            } catch {
                isActive = false
                message  = "Connection error: \(error.localizedDescription)"
            }
            isBusy = false
        }
    }

    private func parseAndSetExpiration(_ expStr: String) {
        let clean = expStr.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty || clean == "0" || clean.lowercased() == "false" || clean.lowercased() == "lifetime" {
            expirationDate = nil
            UserDefaults.standard.removeObject(forKey: "cryptoric_expiration_timestamp")
            return
        }

        if let expTs = Double(clean), expTs > 0 {
            let d = Date(timeIntervalSince1970: expTs)
            expirationDate = d
            UserDefaults.standard.set(expTs, forKey: "cryptoric_expiration_timestamp")
            return
        }

        let iso = ISO8601DateFormatter()
        if let d = iso.date(from: clean) {
            expirationDate = d
            UserDefaults.standard.set(d.timeIntervalSince1970, forKey: "cryptoric_expiration_timestamp")
            return
        }

        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        for fmt in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd", "dd/MM/yyyy HH:mm:ss", "MM/dd/yyyy HH:mm:ss"] {
            df.dateFormat = fmt
            if let d = df.date(from: clean) {
                expirationDate = d
                UserDefaults.standard.set(d.timeIntervalSince1970, forKey: "cryptoric_expiration_timestamp")
                return
            }
        }
    }

    private func persistActivation(key: String) {
        if rememberKey {
            save(key, for: keyAccount)
            save("true", for: activatedAccount)
            UserDefaults.standard.set(key, forKey: "cryptoric_key")
            UserDefaults.standard.set(true, forKey: "cryptoric_activated")
            if let exp = expirationDate {
                UserDefaults.standard.set(exp.timeIntervalSince1970, forKey: "cryptoric_expiration_timestamp")
            }
        }
    }

    func rememberedKey() -> String? {
        string(for: keyAccount) ?? UserDefaults.standard.string(forKey: "cryptoric_key")
    }

    func refresh() {
        if let savedKey = rememberedKey(), !savedKey.isEmpty {
            activate(key: savedKey)
        } else {
            deactivate()
        }
    }

    func deactivate() {
        stopHeartbeat()
        if let token = sessionToken, !token.isEmpty {
            sessionToken = nil
            Task.detached { [token] in
                await Self.sendDisconnect(sessionToken: token)
            }
        }
        delete(keyAccount)
        delete(activatedAccount)
        UserDefaults.standard.removeObject(forKey: "cryptoric_key")
        UserDefaults.standard.set(false, forKey: "cryptoric_activated")
        UserDefaults.standard.removeObject(forKey: "cryptoric_expiration_timestamp")
        isActive  = false
        expirationDate = nil
        message   = "Activation removed from this device"
    }

    // MARK: - Heartbeat & Remote Killswitch

    private func startHeartbeat() {
        stopHeartbeat()
        guard sessionToken != nil else { return }

        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: UInt64(Self.heartbeatIntervalSeconds * 1_000_000_000))
                } catch {
                    break
                }
                guard !Task.isCancelled, let self, let token = self.sessionToken, !token.isEmpty else {
                    break
                }
                await self.sendHeartbeat(sessionToken: token)
            }
        }
    }

    private func stopHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = nil
    }

    private func sendHeartbeat(sessionToken token: String) async {
        // Local expiry guard
        if let exp = expirationDate, Date() > exp {
            deactivate()
            message = "License has expired."
            return
        }

        let params = [
            URLQueryItem(name: "action",        value: "heartbeat"),
            URLQueryItem(name: "identifier",    value: Self.apiIdentifier),
            URLQueryItem(name: "secret",        value: Self.apiSecret),
            URLQueryItem(name: "session_token", value: token)
        ]

        guard let (json, _, _) = try? await Self.postForm(params: params) else { return }

        // Check explicit terminate flag
        let terminateVal: Bool
        if let b = json["terminate"] as? Bool {
            terminateVal = b
        } else if let i = json["terminate"] as? Int {
            terminateVal = (i == 1)
        } else if let s = json["terminate"] as? String {
            terminateVal = (s.lowercased() == "true" || s == "1")
        } else {
            terminateVal = false
        }

        // Check if server explicitly rejected the session (paused / stopped / deleted / expired / revoked)
        let explicitStatus = json["success"] ?? json["ok"] ?? json["valid"]
        let isRejected: Bool
        if let b = explicitStatus as? Bool {
            isRejected = !b
        } else if let i = explicitStatus as? Int {
            isRejected = (i == 0)
        } else if let s = explicitStatus as? String {
            let clean = s.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            isRejected = (clean == "false" || clean == "0")
        } else {
            isRejected = false
        }

        // Check enforcement directive (e.g. kill, notify_and_exit, terminate, exit)
        let hasKillEnforcement: Bool
        if let enforcement = json["enforcement"] as? [String: Any],
           let action = (enforcement["action"] as? String)?.lowercased() {
            hasKillEnforcement = ["kill", "kill_process", "notify_and_exit", "terminate", "exit"].contains(action)
        } else {
            hasKillEnforcement = false
        }

        if terminateVal || isRejected || hasKillEnforcement {
            let reason = (json["message"] as? String)
                ?? ((json["enforcement"] as? [String: Any])?["custom_message"] as? String)
                ?? "Session terminated by administrator."
            deactivate()
            message = reason
            return
        }

        if let notif = json["notification"] as? [String: Any] {
            let title = (notif["title"] as? String) ?? "Notice"
            let body  = (notif["message"] as? String) ?? ""
            if !body.isEmpty {
                message = "\(title): \(body)"
            }
            if (notif["popup"] as? Bool) ?? true {
                presentAlert(title: title, message: body)
            }
        }
    }

    private static func sendDisconnect(sessionToken token: String) async {
        let params = [
            URLQueryItem(name: "action",        value: "disconnect"),
            URLQueryItem(name: "identifier",    value: Self.apiIdentifier),
            URLQueryItem(name: "secret",        value: Self.apiSecret),
            URLQueryItem(name: "session_token", value: token)
        ]
        _ = try? await postForm(params: params)
    }

    private func presentAlert(title: String, message: String) {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }),
              let rootVC = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController else {
            return
        }
        var topVC = rootVC
        while let presented = topVC.presentedViewController {
            topVC = presented
        }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        topVC.present(alert, animated: true)
    }

    // MARK: - CryptoricAuth v2 API Verification (POST /api/v1, form-urlencoded)

    private static func postForm(params: [URLQueryItem]) async throws -> ([String: Any], HTTPURLResponse, String) {
        guard let requestURL = URL(string: apiBaseURL) else {
            throw CryptoricError("Invalid API URL configuration")
        }

        var formComponents = URLComponents()
        formComponents.queryItems = params
        let encodedBody = formComponents.percentEncodedQuery ?? ""

        var request = URLRequest(url: requestURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
        request.httpBody = encodedBody.data(using: .utf8)

        let (data, response) = try await URLSession.shared.data(for: request)

        guard let http = response as? HTTPURLResponse else {
            throw CryptoricError("Server returned an invalid response")
        }

        guard (200...299).contains(http.statusCode) else {
            throw CryptoricError("Server HTTP Error: \(http.statusCode)")
        }

        let rawString = String(data: data, encoding: .utf8) ?? ""

        // Extract clean JSON payload between the first '{' and last '}'
        var jsonData = data
        if let firstBrace = rawString.firstIndex(of: "{"),
           let lastBrace = rawString.lastIndex(of: "}") {
            let jsonString = String(rawString[firstBrace...lastBrace])
            if let extractedData = jsonString.data(using: .utf8) {
                jsonData = extractedData
            }
        }

        guard let json = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            throw CryptoricError("Invalid response from auth server: \(rawString)")
        }

        return (json, http, rawString)
    }

    private func verifyLicense(key: String) async throws -> CryptoricLicenseResponse {
        let hwid = persistentHWID
        let deviceName = UIDevice.current.name
        let platform = "iOS \(UIDevice.current.systemVersion)"

        let params = [
            URLQueryItem(name: "action",         value: "verify"),
            URLQueryItem(name: "identifier",     value: Self.apiIdentifier),
            URLQueryItem(name: "secret",         value: Self.apiSecret),
            URLQueryItem(name: "key",            value: key),
            URLQueryItem(name: "hwid",           value: hwid),
            URLQueryItem(name: "device",         value: deviceName),
            URLQueryItem(name: "platform",       value: platform),
            URLQueryItem(name: "client_version", value: Self.appVersion)
        ]

        let (json, http, _) = try await Self.postForm(params: params)

        // Anti-clock-tampering: compare device clock against HTTP Date header
        if let dateStr = http.value(forHTTPHeaderField: "Date") {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            if let serverDate = df.date(from: dateStr),
               serverDate.timeIntervalSince(Date()) > 300 {
                throw CryptoricError("System clock mismatch detected. Enable automatic date & time.")
            }
        }

        let rawSuccess: Any? = json["success"] ?? json["ok"] ?? json["valid"]
        let successVal: Bool
        if let boolVal = rawSuccess as? Bool {
            successVal = boolVal
        } else if let intVal = rawSuccess as? Int {
            successVal = (intVal == 1)
        } else if let strVal = rawSuccess as? String {
            let s = strVal.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            successVal = (s == "true" || s == "1")
        } else {
            successVal = false
        }

        let messageVal = json["message"] as? String
        let tokenVal   = (json["session_token"] as? String)
            ?? ((json["data"] as? [String: Any])?["session_token"] as? String)

        var expiresVal: String? = nil
        if let exp = json["expires"], !(exp is NSNull) {
            expiresVal = "\(exp)"
        } else if let exp = json["expiry"], !(exp is NSNull) {
            expiresVal = "\(exp)"
        } else if let exp = json["expires_at"], !(exp is NSNull) {
            expiresVal = "\(exp)"
        } else if let exp = json["expires_timestamp"], !(exp is NSNull) {
            if let expBool = exp as? Bool, !expBool {
                expiresVal = nil
            } else {
                expiresVal = "\(exp)"
            }
        } else if let dataObj = json["data"] as? [String: Any] {
            if let expTs = dataObj["expires_timestamp"], !(expTs is NSNull) {
                if let expBool = expTs as? Bool, !expBool {
                    expiresVal = nil
                } else {
                    expiresVal = "\(expTs)"
                }
            } else if let expAt = dataObj["expires_at"], !(expAt is NSNull) {
                expiresVal = "\(expAt)"
            }
        } else if let licObj = json["license"] as? [String: Any] {
            if let expAt = licObj["expires_at"], !(expAt is NSNull) {
                expiresVal = "\(expAt)"
            }
        }

        return CryptoricLicenseResponse(
            success: successVal,
            message: messageVal,
            expires: expiresVal,
            sessionToken: tokenVal
        )
    }

    // MARK: - Keychain Storage

    private func string(for account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String:       kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String:  true,
            kSecMatchLimit as String:  kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func save(_ value: String, for account: String) {
        let base: [String: Any] = [
            kSecClass as String:       kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(base as CFDictionary)
        var item = base
        item[kSecValueData as String]     = Data(value.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }

    private func delete(_ account: String) {
        let query: [String: Any] = [
            kSecClass as String:       kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - CryptoricAuth Response Model

private struct CryptoricLicenseResponse {
    let success: Bool
    let message: String?
    let expires: String?
    let sessionToken: String?
}

// MARK: - Helper Error

private struct CryptoricError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { self.errorDescription = message }
}
