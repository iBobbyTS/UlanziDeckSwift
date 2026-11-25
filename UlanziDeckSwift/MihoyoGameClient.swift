import CryptoKit
import Foundation

// MARK: - 游戏与状态模型

nonisolated enum MihoyoGame: String, Codable, Equatable, CaseIterable, Sendable {
    case genshin
    case starRail
    case zenlessZoneZero

    var displayName: String {
        switch self {
        case .genshin:
            return "原神"
        case .starRail:
            return "崩坏：星穹铁道"
        case .zenlessZoneZero:
            return "绝区零"
        }
    }

    var shortDisplayName: String {
        switch self {
        case .genshin:
            return "原神"
        case .starRail:
            return "星铁"
        case .zenlessZoneZero:
            return "绝区零"
        }
    }

    var staminaShortName: String {
        switch self {
        case .genshin:
            return "树脂"
        case .starRail:
            return "开拓力"
        case .zenlessZoneZero:
            return "电量"
        }
    }

    var dailyShortName: String {
        switch self {
        case .genshin:
            return "每日委托"
        case .starRail:
            return "每日实训"
        case .zenlessZoneZero:
            return "每日活跃度"
        }
    }

    var buttonBackgroundAssetName: String {
        switch self {
        case .genshin:
            return "MihoyoGenshinBackground"
        case .starRail:
            return "MihoyoStarRailBackground"
        case .zenlessZoneZero:
            return "MihoyoZenlessZoneZeroBackground"
        }
    }
}

nonisolated struct MihoyoBoundRole: Equatable, Sendable {
    let game: MihoyoGame
    let gameBiz: String
    let gameUID: String
    let region: String
    let nickname: String
    let level: Int?

    var displayName: String {
        if nickname.isEmpty {
            return "UID \(gameUID)"
        }

        return "\(nickname)（\(gameUID)）"
    }
}

nonisolated enum MihoyoGameStatusSource: String, Equatable, Sendable {
    case record
    case widget

    var displayName: String {
        switch self {
        case .record:
            return "实时便笺"
        case .widget:
            return "小组件"
        }
    }
}

nonisolated struct MihoyoDailyStatus: Equatable, Sendable {
    let game: MihoyoGame
    let role: MihoyoBoundRole?
    let staminaName: String
    let currentStamina: Int?
    let maxStamina: Int?
    let staminaRecoverSeconds: Int?
    let dailyName: String
    let dailyCurrent: Int?
    let dailyMax: Int?
    let dailyDone: Bool?
    let source: MihoyoGameStatusSource

    var staminaMayBeCappedBySource: Bool {
        source == .widget
    }

    var staminaValueText: String {
        Self.valueText(current: currentStamina, maximum: maxStamina)
    }

    var dailyValueText: String {
        Self.valueText(current: dailyCurrent, maximum: dailyMax)
    }

    var staminaColor: MihoyoGameMetricColor {
        Self.staminaColor(current: currentStamina, maximum: maxStamina)
    }

    var dailyColor: MihoyoGameMetricColor {
        Self.dailyColor(game: game, current: dailyCurrent, maximum: dailyMax)
    }

    var buttonTitle: String {
        "\(game.staminaShortName) \(staminaValueText)"
    }

    var buttonSubtitle: String {
        "\(game.dailyShortName) \(dailyValueText)"
    }

    var buttonContent: MihoyoGameButtonContent {
        MihoyoGameButtonContent(
            game: game,
            staminaLabel: game.staminaShortName,
            staminaValue: staminaValueText,
            staminaColor: staminaColor,
            dailyLabel: game.dailyShortName,
            dailyValue: dailyValueText,
            dailyColor: dailyColor
        )
    }

    var recoverDescription: String {
        if let currentStamina, let maxStamina, currentStamina >= maxStamina {
            return "已满或超上限"
        }

        guard let staminaRecoverSeconds, staminaRecoverSeconds > 0 else {
            return "未知"
        }

        return Self.durationText(seconds: staminaRecoverSeconds)
    }

    private static func valueText(current: Int?, maximum: Int?) -> String {
        switch (current, maximum) {
        case let (.some(current), .some(maximum)):
            return "\(current)/\(maximum)"
        case let (.some(current), .none):
            return "\(current)"
        case let (.none, .some(maximum)):
            return "--/\(maximum)"
        case (.none, .none):
            return "--"
        }
    }

    private static func staminaColor(current: Int?, maximum: Int?) -> MihoyoGameMetricColor {
        guard let current, let maximum, maximum > 0 else {
            return .yellow
        }

        if current >= maximum {
            return .red
        }

        if current * 5 < maximum * 4 {
            return .green
        }

        return .yellow
    }

    private static func dailyColor(game: MihoyoGame, current: Int?, maximum: Int?) -> MihoyoGameMetricColor {
        guard let current else {
            return .yellow
        }

        switch game {
        case .genshin:
            if current == 0 {
                return .red
            }
        case .starRail, .zenlessZoneZero:
            if current <= 100 {
                return .red
            }
        }

        if let maximum, maximum > 0, current >= maximum {
            return .green
        }

        return .yellow
    }

    private static func durationText(seconds: Int) -> String {
        let days = seconds / 86_400
        let hours = (seconds % 86_400) / 3_600
        let minutes = (seconds % 3_600) / 60

        if days > 0 {
            return "\(days)天\(hours)小时"
        }

        if hours > 0 {
            return "\(hours)小时\(minutes)分钟"
        }

        return "\(max(1, minutes))分钟"
    }
}

nonisolated enum MihoyoGameMetricColor: Equatable, Sendable {
    case green
    case yellow
    case red
}

nonisolated struct MihoyoGameButtonContent: Equatable, Sendable {
    let game: MihoyoGame
    let staminaLabel: String
    let staminaValue: String
    let staminaColor: MihoyoGameMetricColor
    let dailyLabel: String
    let dailyValue: String
    let dailyColor: MihoyoGameMetricColor

    init(
        game: MihoyoGame,
        staminaLabel: String,
        staminaValue: String,
        staminaColor: MihoyoGameMetricColor = .yellow,
        dailyLabel: String,
        dailyValue: String,
        dailyColor: MihoyoGameMetricColor = .yellow
    ) {
        self.game = game
        self.staminaLabel = staminaLabel
        self.staminaValue = staminaValue
        self.staminaColor = staminaColor
        self.dailyLabel = dailyLabel
        self.dailyValue = dailyValue
        self.dailyColor = dailyColor
    }
}

nonisolated enum MihoyoGameStatusResult: Equatable, Sendable {
    case success(MihoyoDailyStatus)
    case loginRequired
    case loginExpired(String)
    case noBoundRole(MihoyoGame)
    case networkError(String)
}

// MARK: - 服务协议

nonisolated protocol MihoyoGameServicing: Sendable {
    func createQRCodeLogin() async throws -> MihoyoQRLoginSession
    func queryQRCodeLogin(_ session: MihoyoQRLoginSession) async throws -> MihoyoQRCodeStatusResult
    func fetchDailyStatus(game: MihoyoGame, session: MihoyoLoginSession) async -> MihoyoGameStatusResult
}

// MARK: - 网络实现

nonisolated struct MihoyoGameClient: MihoyoGameServicing {
    private static let hypVersion = "1.3.3.182"
    private static let passportAppID = "ddxf5dufpuyo"

    private static let passportBaseURL = URL(string: "https://passport-api.mihoyo.com")!
    private static let recordBaseURL = URL(string: "https://api-takumi-record.mihoyo.com")!

    private let urlSession: URLSession
    private let timeoutSeconds: TimeInterval

    init(urlSession: URLSession = .shared, timeoutSeconds: TimeInterval = 10) {
        self.urlSession = urlSession
        self.timeoutSeconds = timeoutSeconds
    }

    func createQRCodeLogin() async throws -> MihoyoQRLoginSession {
        let deviceID = MihoyoCrypto.randomHex(32) + MihoyoCrypto.randomHex(32)
        let payload = try await requestAPIPayload(
            method: "POST",
            url: Self.passportBaseURL.appending(path: "/account/ma-cn-passport/app/createQRLogin"),
            headers: qrLoginHeaders(deviceID: deviceID),
            jsonBody: [:]
        )
        let data = try apiData(payload)
        let ticket = MihoyoJSON.string(data["ticket"])
        let url = MihoyoJSON.string(data["url"])
        guard !ticket.isEmpty, !url.isEmpty else {
            throw MihoyoAPIError(retcode: nil, message: "二维码响应缺少 ticket 或 url")
        }

        return MihoyoQRLoginSession(ticket: ticket, url: url, deviceID: deviceID)
    }

    func queryQRCodeLogin(_ session: MihoyoQRLoginSession) async throws -> MihoyoQRCodeStatusResult {
        let payload = try await requestAPIPayload(
            method: "POST",
            url: Self.passportBaseURL.appending(path: "/account/ma-cn-passport/app/queryQRLoginStatus"),
            headers: qrLoginHeaders(deviceID: session.deviceID),
            jsonBody: ["ticket": session.ticket]
        )
        let data = try apiData(payload)
        let status = MihoyoJSON.string(data["status"])

        switch status {
        case "Created":
            return .waitingForScan
        case "Scanned":
            return .scanned
        case "Confirmed":
            return .confirmed(try loginSession(fromConfirmedData: data))
        case "Expired":
            return .expired("二维码已过期")
        case "Cancelled", "Canceled":
            return .failed("扫码登录已取消")
        default:
            return .failed(status.isEmpty ? "未知扫码状态" : "未知扫码状态：\(status)")
        }
    }

    func fetchDailyStatus(game: MihoyoGame, session: MihoyoLoginSession) async -> MihoyoGameStatusResult {
        do {
            let payload = try await widgetPayload(game: game, session: session)
            let status = MihoyoGameStatusMapper.dailyStatus(for: game, data: try apiData(payload), source: .widget)
            guard status.currentStamina != nil, let maxStamina = status.maxStamina, maxStamina > 0,
                  status.dailyCurrent != nil, let dailyMax = status.dailyMax, dailyMax > 0 else {
                return .networkError("米游社小组件未返回完整的体力和日常进度")
            }
            return .success(status)
        } catch let error as MihoyoAPIError {
            return error.isAuthFailure ? .loginExpired(error.userMessage) : .networkError(error.userMessage)
        } catch {
            return .networkError(error.localizedDescription)
        }
    }

    private func widgetPayload(game: MihoyoGame, session: MihoyoLoginSession) async throws -> [String: Any] {
        var headers: [String: String] = [
            "Cookie": session.widgetCookieHeader,
            "Accept": "application/json, text/plain, */*",
            "Origin": "https://webstatic.mihoyo.com",
            "Referer": "https://webstatic.mihoyo.com/",
            "x-rpc-client_type": "5",
            "x-rpc-app_version": "2.99.1",
            "x-rpc-device_id": session.deviceID,
            "X-Requested-With": "com.mihoyo.hyperion",
            "User-Agent": "Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 Mobile Safari/537.36 miHoYoBBS/2.99.1",
        ]
        let path: String
        switch game {
        case .genshin:
            path = "/game_record/genshin/aapi/widget/v2"
            headers["DS"] = MihoyoCrypto.widgetDSToken(.ios)
            headers["Referer"] = "https://app.mihoyo.com"
            headers["x-rpc-client_type"] = "1"
            headers["x-rpc-channel"] = "appstore"
        case .starRail:
            path = "/game_record/app/hkrpg/aapi/widget"
            headers["DS"] = MihoyoCrypto.widgetDSToken(.data)
            headers["Referer"] = "https://app.mihoyo.com"
            headers["x-rpc-client_type"] = "2"
            headers["x-rpc-channel"] = "appstore"
            headers["x-rpc-app_version"] = "2.63.1"
            headers["x-rpc-device_id"] = ""
            headers["x-rpc-device_fp"] = ""
            headers["User-Agent"] = "WidgetExtension/231 CFNetwork/1390 Darwin/22.0.0"
        case .zenlessZoneZero:
            path = "/event/game_record_zzz/api/zzz/widget"
            headers["DS"] = MihoyoCrypto.widgetDSToken(.record)
            headers["x-rpc-app_version"] = "2.40.1"
            headers["x-rpc-page"] = "3.1.3_#/rpg"
            headers["x-rpc-language"] = "zh-cn"
            headers["User-Agent"] = "WidgetExtension/434 CFNetwork/1492.0.1 Darwin/23.3.0"
        }
        return try await requestAPIPayload(method: "GET", url: Self.recordBaseURL.appending(path: path), headers: headers)
    }

    private func loginSession(fromConfirmedData data: [String: Any]) throws -> MihoyoLoginSession {
        let userInfo = data["user_info"] as? [String: Any] ?? [:]
        let accountID = MihoyoJSON.firstString(userInfo, keys: ["aid", "uid", "account_id"])
        let mid = MihoyoJSON.string(userInfo["mid"])
        guard !accountID.isEmpty, !mid.isEmpty else {
            throw MihoyoAPIError(retcode: nil, message: "扫码响应缺少账号信息")
        }

        let tokens = data["tokens"] as? [[String: Any]] ?? []
        let stoken = tokens.lazy.compactMap { token -> String? in
            let name = MihoyoJSON.string(token["name"])
            let value = MihoyoJSON.string(token["token"])
            guard ["stoken_v2", "stoken"].contains(name) || MihoyoJSON.int(token["token_type"]) == 1,
                  value.hasPrefix("v2_"), value.count > 3 else {
                return nil
            }
            return value
        }.first
        guard let stoken else {
            throw MihoyoAPIError(retcode: nil, message: "扫码响应缺少有效的 SToken v2")
        }
        return MihoyoLoginSession(
            accountID: accountID,
            stokenV2: stoken,
            mid: mid,
            deviceID: MihoyoCrypto.randomDeviceID()
        )
    }

    private func qrLoginHeaders(deviceID: String) -> [String: String] {
        [
            "x-rpc-device_id": deviceID,
            "User-Agent": "HYPContainer/\(Self.hypVersion)",
            "x-rpc-app_id": Self.passportAppID,
            "x-rpc-client_type": "3",
        ]
    }

    private func requestAPIPayload(
        method: String,
        url: URL,
        queryItems: [URLQueryItem]? = nil,
        headers: [String: String] = [:],
        jsonBody: [String: Any]? = nil
    ) async throws -> [String: Any] {
        let payload = try await requestJSON(
            method: method,
            url: url,
            queryItems: queryItems,
            headers: headers,
            jsonBody: jsonBody
        )
        let retcode = MihoyoJSON.int(payload["retcode"]) ?? -1
        guard retcode == 0 else {
            throw MihoyoAPIError(retcode: retcode, message: MihoyoJSON.string(payload["message"]))
        }

        return payload
    }

    private func apiData(_ payload: [String: Any]) throws -> [String: Any] {
        guard let data = payload["data"] as? [String: Any] else {
            throw MihoyoAPIError(retcode: MihoyoJSON.int(payload["retcode"]), message: "响应缺少 data")
        }

        return data
    }

    private func requestJSON(
        method: String,
        url: URL,
        queryItems: [URLQueryItem]? = nil,
        headers: [String: String],
        jsonBody: [String: Any]? = nil
    ) async throws -> [String: Any] {
        var requestURL = url
        if let queryItems {
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            components?.queryItems = queryItems
            if let composedURL = components?.url {
                requestURL = composedURL
            }
        }

        var request = URLRequest(url: requestURL)
        request.httpMethod = method
        request.timeoutInterval = timeoutSeconds
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }

        if let jsonBody {
            request.httpBody = try JSONSerialization.data(withJSONObject: jsonBody)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let data: Data
        do {
            data = try await AuthenticatedHTTPResponseLoader.data(
                for: request,
                urlSession: urlSession
            )
        } catch AuthenticatedHTTPResponseError.unauthorized {
            throw MihoyoAPIError(retcode: 401, message: "登录凭据无效或已过期")
        }
        guard let payload = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MihoyoAPIError(retcode: nil, message: "响应不是 JSON 对象")
        }

        return payload
    }
}

// MARK: - 字段映射

nonisolated enum MihoyoGameStatusMapper {
    static func dailyStatus(
        for game: MihoyoGame,
        role: MihoyoBoundRole? = nil,
        data: [String: Any],
        source: MihoyoGameStatusSource
    ) -> MihoyoDailyStatus {
        switch game {
        case .genshin:
            let daily = (data["daily_task"] ?? data["daily"]) as? [String: Any] ?? [:]
            let resin = data["resin"] as? [String: Any] ?? [:]
            let finished = MihoyoJSON.int(data["finished_task_num"]) ?? MihoyoJSON.int(daily["finished_num"])
            let total = MihoyoJSON.int(data["total_task_num"]) ?? MihoyoJSON.int(daily["total_num"])
            let claimed = (data["is_extra_task_reward_received"] ?? daily["is_extra_task_reward_received"]) as? Bool
            let dailyDone = claimed ?? finished.flatMap { finished in total.map { finished == $0 } }
            return MihoyoDailyStatus(
                game: game,
                role: role,
                staminaName: "树脂",
                currentStamina: MihoyoJSON.int(data["current_resin"]) ?? MihoyoJSON.int(resin["current"]),
                maxStamina: MihoyoJSON.int(data["max_resin"]) ?? MihoyoJSON.int(resin["max"]),
                staminaRecoverSeconds: MihoyoJSON.int(data["resin_recovery_time"]),
                dailyName: "每日委托",
                dailyCurrent: finished,
                dailyMax: total,
                dailyDone: dailyDone,
                source: source
            )
        case .starRail:
            let training = data["daily_training"] as? [String: Any] ?? [:]
            let stamina = data["stamina"] as? [String: Any] ?? [:]
            let current = MihoyoJSON.int(data["current_train_score"]) ?? MihoyoJSON.int(training["current"])
            let maximum = MihoyoJSON.int(data["max_train_score"]) ?? MihoyoJSON.int(training["max"])
            return MihoyoDailyStatus(
                game: game,
                role: role,
                staminaName: "开拓力",
                currentStamina: MihoyoJSON.int(data["current_stamina"]) ?? MihoyoJSON.int(stamina["current"]),
                maxStamina: MihoyoJSON.int(data["max_stamina"]) ?? MihoyoJSON.int(stamina["max"]),
                staminaRecoverSeconds: MihoyoJSON.int(data["stamina_recover_time"]),
                dailyName: "每日实训",
                dailyCurrent: current,
                dailyMax: maximum,
                dailyDone: current.flatMap { current in maximum.map { current == $0 } },
                source: source
            )
        case .zenlessZoneZero:
            let energy = data["energy"] as? [String: Any] ?? [:]
            let progress = energy["progress"] as? [String: Any] ?? [:]
            let vitality = data["vitality"] as? [String: Any] ?? [:]
            let dailyCurrent = MihoyoJSON.int(vitality["current"])
            let dailyMax = MihoyoJSON.int(vitality["max"])
            return MihoyoDailyStatus(
                game: game,
                role: role,
                staminaName: "电量",
                currentStamina: MihoyoJSON.int(progress["current"]),
                maxStamina: MihoyoJSON.int(progress["max"]),
                staminaRecoverSeconds: MihoyoJSON.int(energy["restore"]),
                dailyName: "活跃度",
                dailyCurrent: dailyCurrent,
                dailyMax: dailyMax,
                dailyDone: dailyCurrent.flatMap { current in dailyMax.map { current == $0 } },
                source: source
            )
        }
    }
}

// MARK: - 辅助类型

nonisolated private struct MihoyoAPIError: Error, Equatable, LocalizedError {
    let retcode: Int?
    let message: String

    var errorDescription: String? {
        userMessage
    }

    var userMessage: String {
        message.isEmpty ? "请求失败" : message
    }

    var isAuthFailure: Bool {
        if let retcode, [-100, -101, 401, 10103].contains(retcode) {
            return true
        }

        let lowercasedMessage = message.lowercased()
        return ["cookie", "stoken", "login", "auth", "登录", "失效", "过期"].contains {
            lowercasedMessage.contains($0.lowercased())
        }
    }
}

nonisolated private enum MihoyoCrypto {
    private static let dsSalt = "xV8v4Qu54lUKrEYFZkJhB8cuOh9Asafs"

    static func randomDeviceID() -> String {
        UUID().uuidString.lowercased()
    }

    static func randomHex(_ length: Int) -> String {
        let alphabet = Array("0123456789abcdef")
        return String((0..<length).map { _ in alphabet.randomElement() ?? "0" })
    }

    enum WidgetSignature: Equatable {
        case ios, data, record
    }

    static func widgetDSToken(_ profile: WidgetSignature) -> String {
        let timestamp = Int(Date().timeIntervalSince1970)
        let nonce: String
        let input: String
        switch profile {
        case .ios:
            let alphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789")
            nonce = String((0..<6).compactMap { _ in alphabet.randomElement() })
            input = "salt=9ttJY72HxbjwWRNHJvn0n2AYue47nYsK&t=\(timestamp)&r=\(nonce)"
        case .data, .record:
            nonce = String(Int.random(in: 100_000...200_000))
            let salt = profile == .data ? "t0qEgfub6cvueAPgR5m9aQWWVciEer7v" : dsSalt
            input = "salt=\(salt)&t=\(timestamp)&r=\(nonce)&b=&q="
        }
        return "\(timestamp),\(nonce),\(md5(input))"
    }

    private static func md5(_ text: String) -> String {
        let digest = Insecure.MD5.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

nonisolated enum MihoyoJSON {
    static func string(_ value: Any?) -> String {
        switch value {
        case let string as String:
            return string
        case let number as NSNumber:
            return number.stringValue
        case let value?:
            return "\(value)"
        case nil:
            return ""
        }
    }

    static func firstString(_ dictionary: [String: Any], keys: [String]) -> String {
        for key in keys {
            let value = string(dictionary[key])
            if !value.isEmpty {
                return value
            }
        }

        return ""
    }

    static func int(_ value: Any?) -> Int? {
        guard let value else {
            return nil
        }

        if let number = value as? NSNumber {
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else {
                return nil
            }

            return number.intValue
        }

        if let int = value as? Int {
            return int
        }

        if let string = value as? String {
            return Int(string)
        }

        return nil
    }
}
