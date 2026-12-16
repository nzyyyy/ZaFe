import Foundation

/// Keyless DeepL translation through the anonymous endpoint used by DeepL's
/// interactive clients. It returns the same payload as the official text API
/// without a key, in a single request.
enum DeepLWebTranslation {
    private static let endpoint = URL(string: "https://oneshot-free.www.deepl.com/v1/translate")!
    private static let versionLookup = URL(string: "https://itunes.apple.com/lookup?id=1552407475&country=us")!
    private static let appBuild = "5443737"
    private static let osVersion = "26.0"
    private static let fallbackVersion = "26.60"

    private struct Request: Encodable {
        struct Application: Encodable {
            let os = "iOS"
            let osVersion: String
            let appVersion: String
            let appBuild: String
            let instanceID: String

            enum CodingKeys: String, CodingKey {
                case os
                case osVersion = "os_version"
                case appVersion = "app_version"
                case appBuild = "app_build"
                case instanceID = "instance_id"
            }
        }

        let text: [String]
        let targetLang: String
        let sourceLang: String?
        let usageType = "translate"
        let application: Application

        enum CodingKeys: String, CodingKey {
            case text
            case targetLang = "target_lang"
            case sourceLang = "source_lang"
            case usageType = "usage_type"
            case application = "app_information"
        }
    }

    private struct Response: Decodable {
        struct Translation: Decodable { let text: String }
        let translations: [Translation]
    }

    static func translate(_ job: TranslationJob) async throws -> String {
        let version = await AppVersion.shared.version()
        let request = request(for: job, appVersion: version,
                              instanceID: ClientIdentifiers.instanceID, sessionID: ClientIdentifiers.sessionID)
        let (data, status) = try await TranslationHTTP.send(request)
        return try result(from: data, status: status)
    }

    static func request(for job: TranslationJob, appVersion: String, instanceID: String,
                        sessionID: String) -> URLRequest {
        let body = Request(text: [job.text],
                           targetLang: languageCode(job.target, isTarget: true),
                           sourceLang: job.source.map { languageCode($0, isTarget: false) },
                           application: .init(osVersion: osVersion, appVersion: appVersion,
                                              appBuild: appBuild, instanceID: instanceID))
        var request = URLRequest(url: endpoint, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("None", forHTTPHeaderField: "Authorization")
        request.setValue("DeepL/\(appVersion) CFNetwork/3826.600.41 Darwin/25.0.0", forHTTPHeaderField: "User-Agent")
        request.setValue(osVersion, forHTTPHeaderField: "x-app-os-version")
        request.setValue(instanceID, forHTTPHeaderField: "x-app-instance-id")
        request.setValue(sessionID, forHTTPHeaderField: "x-app-session-id")
        request.httpBody = try? JSONEncoder().encode(body)
        return request
    }

    static func result(from data: Data, status: Int?) throws -> String {
        switch status {
        case 400: throw OnlineTranslationError.unsupportedLanguages
        case 413: throw OnlineTranslationError.textTooLong
        case 456: throw OnlineTranslationError.quota
        default: try TranslationHTTP.validate(status)
        }
        guard let translation = (try? JSONDecoder().decode(Response.self, from: data))?.translations.first?.text,
              !translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw OnlineTranslationError.emptyResult
        }
        return translation
    }

    static func languageCode(_ language: Locale.Language, isTarget: Bool) -> String {
        let identifier = TranslationLanguages.identifier(language)
        let base = language.languageCode?.identifier.lowercased() ?? identifier.lowercased()
        switch base {
        case "zh": return isTarget ? identifier : "zh"
        case "en": return isTarget ? (language.region?.identifier == "GB" ? "en-GB" : "en-US") : "en"
        case "pt": return isTarget ? (language.region?.identifier == "PT" ? "pt-PT" : "pt-BR") : "pt"
        default: return identifier.lowercased()
        }
    }

    private enum ClientIdentifiers {
        private static let instanceKey = "deepLWebInstanceID"

        static let instanceID: String = {
            let defaults = UserDefaults.standard
            if let stored = defaults.string(forKey: instanceKey) { return stored }
            let value = UUID().uuidString.lowercased()
            defaults.set(value, forKey: instanceKey)
            return value
        }()

        static let sessionID = UUID().uuidString.lowercased()
    }

    /// DeepL pins the anonymous endpoint to the current client build, so the
    /// App Store version is resolved once and reused for a day.
    private actor AppVersion {
        static let shared = AppVersion()

        private static let lifetime: TimeInterval = 24 * 60 * 60
        private static let retryDelay: TimeInterval = 15 * 60
        private static let cacheKey = "deepLWebAppVersion"
        private static let cacheDateKey = "deepLWebAppVersionDate"

        private var cached: (version: String, at: Date, isFallback: Bool)?

        func version() async -> String {
            let defaults = UserDefaults.standard
            if let stored = defaults.string(forKey: Self.cacheKey),
               let date = defaults.object(forKey: Self.cacheDateKey) as? Date,
               Date().timeIntervalSince(date) < Self.lifetime, Self.isVersion(stored) {
                return stored
            }
            if let cached {
                let lifetime = cached.isFallback ? Self.retryDelay : Self.lifetime
                if Date().timeIntervalSince(cached.at) < lifetime { return cached.version }
            }
            if let version = await fetch() {
                defaults.set(version, forKey: Self.cacheKey)
                defaults.set(Date(), forKey: Self.cacheDateKey)
                cached = (version, Date(), false)
                return version
            }
            cached = (fallbackVersion, Date(), true)
            return fallbackVersion
        }

        private func fetch() async -> String? {
            var request = URLRequest(url: versionLookup, timeoutInterval: 2)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            guard let (data, status) = try? await TranslationHTTP.send(request), status == 200,
                  let version = Self.parse(data) else { return nil }
            return version
        }

        private static func parse(_ data: Data) -> String? {
            struct Lookup: Decodable {
                struct App: Decodable {
                    let trackID: Int
                    let bundleID: String
                    let artistName: String
                    let version: String
                }
                let resultCount: Int
                let results: [App]
            }
            guard let lookup = try? JSONDecoder().decode(Lookup.self, from: data),
                  lookup.resultCount == 1, let app = lookup.results.first,
                  app.trackID == 1_552_407_475, app.bundleID == "com.linguee.DeepLMobileTranslator",
                  app.artistName == "DeepL SE", isVersion(app.version) else { return nil }
            return app.version
        }

        private static func isVersion(_ value: String) -> Bool {
            let parts = value.split(separator: ".", omittingEmptySubsequences: false)
            return (2 ... 4).contains(parts.count) && parts.allSatisfy { part in
                !part.isEmpty && part.allSatisfy(\.isASCII) && part.allSatisfy(\.isNumber)
            }
        }
    }
}
