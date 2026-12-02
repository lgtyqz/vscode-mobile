import CryptoKit
import Foundation
import Security

struct ChatGPTModel: Decodable, Identifiable {
    let slug: String
    let displayName: String
    let visibility: String?

    var id: String { slug }

    private enum CodingKeys: String, CodingKey {
        case slug, visibility
        case displayName = "display_name"
    }
}

struct ChatGPTProfile: Codable {
    let clientID: String
    let subject: String
    let email: String?
    var tokens: ChatGPTTokens?

    var hasPlanPermission: Bool {
        let scopes = Set(tokens?.scope.split(separator: " ").map(String.init) ?? [])
        return scopes.contains("chatgpt.tokens.use.direct") && scopes.contains("resource.invoke")
    }
}

struct ChatGPTTokens: Codable {
    let accessToken: String
    let refreshToken: String?
    let idToken: String?
    let scope: String
    let expiry: Date
}

struct ChatGPTSignInAttempt {
    private static let registrationClient = "dynamic_agent_client"
    private let redirect: URL
    private let state: String
    private let nonce: String
    private let verifier: String
    let previous: ChatGPTProfile?
    let authorizationURL: URL

    init(redirect: URL, hostID: String, previous: ChatGPTProfile?) throws {
        self.redirect = redirect
        self.previous = previous
        state = try Self.random()
        nonce = try Self.random()
        verifier = try Self.random()
        let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        var url = URLComponents(string: ChatGPTAccounts.issuer + "/api/accounts/authorize")!
        url.queryItems = [
            URLQueryItem(name: "client_id", value: previous?.clientID ?? Self.registrationClient),
            URLQueryItem(name: "ext_agent_host_id", value: hostID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: redirect.absoluteString),
            URLQueryItem(name: "scope", value: "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"),
            URLQueryItem(name: "resource", value: ChatGPTAccounts.resource),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "nonce", value: nonce),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: challenge)
        ]
        if let previous {
            if let email = previous.email { url.queryItems?.append(URLQueryItem(name: "login_hint", value: email)) }
            if let hint = previous.tokens?.idToken { url.queryItems?.append(URLQueryItem(name: "id_token_hint", value: hint)) }
            if previous.tokens != nil && !previous.hasPlanPermission {
                url.queryItems?.append(URLQueryItem(name: "prompt", value: "consent"))
            }
        } else {
            url.queryItems?.append(URLQueryItem(name: "agent_name_hint", value: "Mobile Workspace"))
        }
        guard let authorizationURL = url.url else { throw WorkspaceError("Could not open ChatGPT sign-in.") }
        self.authorizationURL = authorizationURL
    }

    func callback(_ url: URL) -> Result<(code: String, clientID: String), WorkspaceError>? {
        guard url.scheme == redirect.scheme, url.host == redirect.host, url.port == redirect.port,
              url.path == redirect.path,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        var params: [String: String] = [:]
        for item in items {
            guard let value = item.value, params.updateValue(value, forKey: item.name) == nil else { return nil }
        }
        guard params["state"] == state else { return nil }
        if params["error"] != nil {
            return .failure(WorkspaceError("ChatGPT sign-in was declined or interrupted."))
        }
        guard let code = params["code"], !code.isEmpty,
              let clientID = params["client_id"] ?? previous?.clientID,
              !clientID.isEmpty, clientID != Self.registrationClient,
              previous == nil || clientID == previous?.clientID else {
            return .failure(WorkspaceError("OpenAI did not return a valid ChatGPT registration."))
        }
        return .success((code, clientID))
    }

    func exchange(code: String, clientID: String) async throws -> ChatGPTProfile {
        let tokens = try await ChatGPTAccounts.requestTokens([
            "grant_type": "authorization_code", "client_id": clientID, "code": code,
            "code_verifier": verifier, "redirect_uri": redirect.absoluteString,
            "resource": ChatGPTAccounts.resource
        ])
        guard let token = tokens.idToken else { throw WorkspaceError("OpenAI did not return an account identity.") }
        let identity = try await ChatGPTAccounts.verify(token, clientID: clientID, nonce: nonce)
        guard previous == nil || previous?.subject == identity.subject else {
            throw WorkspaceError("OpenAI returned a different account. Sign out before connecting another account.")
        }
        return ChatGPTProfile(clientID: clientID, subject: identity.subject, email: identity.email, tokens: tokens)
    }

    private static func random() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw WorkspaceError("Could not prepare secure ChatGPT sign-in.")
        }
        return base64URL(Data(bytes))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

final class DisallowRedirects: NSObject, URLSessionTaskDelegate {
    static let shared = DisallowRedirects()

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}

enum ChatGPTAccounts {
    static let issuer = "https://auth.openai.com"
    static let resource = "https://api.openai.com/v1"
    static let usageURL = URL(string: "https://chatgpt.com/settings/usage")!
    private static let accountKey = "codex.chatgpt.account"

    struct Rejection: LocalizedError {
        let code: String
        var errorDescription: String? {
            invalidSession ? "Your ChatGPT session expired. Sign in again." : "OpenAI could not complete ChatGPT sign-in (\(code))."
        }

        var invalidSession: Bool {
            ["invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired",
             "refresh_token_invalidated", "refresh_token_reused"].contains(code)
        }
    }

    static func load() -> ChatGPTProfile? {
        Secrets.read(accountKey).flatMap { try? JSONDecoder().decode(ChatGPTProfile.self, from: Data($0.utf8)) }
    }

    static func save(_ profile: ChatGPTProfile) throws {
        try Secrets.save(String(decoding: JSONEncoder().encode(profile), as: UTF8.self), key: accountKey)
    }

    static func refresh(_ profile: ChatGPTProfile) async throws -> ChatGPTProfile {
        guard let refreshToken = profile.tokens?.refreshToken else { throw Rejection(code: "invalid_refresh_token") }
        let replacement = try await requestTokens([
            "grant_type": "refresh_token", "client_id": profile.clientID, "refresh_token": refreshToken, "resource": resource
        ])
        guard let nextRefresh = replacement.refreshToken, !nextRefresh.isEmpty else {
            throw WorkspaceError("OpenAI did not return a renewed ChatGPT session.")
        }
        var updated = profile
        updated.tokens = ChatGPTTokens(accessToken: replacement.accessToken, refreshToken: nextRefresh,
                                       idToken: profile.tokens?.idToken,
                                       scope: replacement.scope, expiry: replacement.expiry)
        return updated
    }

    static func revoke(_ profile: ChatGPTProfile) async throws {
        guard let refreshToken = profile.tokens?.refreshToken else { return }
        let (_, response) = try await post("/api/accounts/oauth/revoke", fields: [
            "token": refreshToken, "token_type_hint": "refresh_token", "client_id": profile.clientID
        ])
        guard response.statusCode == 200 else { throw WorkspaceError("OpenAI did not confirm session revocation.") }
    }

    static func models(_ token: String) async throws -> [ChatGPTModel] {
        struct Catalog: Decodable { let models: [ChatGPTModel] }
        var request = URLRequest(url: URL(string: resource + "/models")!, timeoutInterval: 25)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request, delegate: DisallowRedirects.shared)
        guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
            throw WorkspaceError("ChatGPT models are unavailable. Check your account and try again.")
        }
        return try JSONDecoder().decode(Catalog.self, from: data).models.filter { $0.visibility == "list" }
    }

    fileprivate static func requestTokens(_ fields: [String: String]) async throws -> ChatGPTTokens {
        struct Reply: Decodable {
            let access_token: String
            let refresh_token: String?
            let id_token: String?
            let token_type: String
            let expires_in: Double
            let scope: String
        }
        let (data, response) = try await post("/api/accounts/oauth/token", fields: fields)
        guard response.statusCode == 200 else {
            let error = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            throw Rejection(code: (error?["error"] as? String) ?? "HTTP \(response.statusCode)")
        }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        guard reply.token_type.lowercased() == "bearer", !reply.access_token.isEmpty, reply.expires_in > 0 else {
            throw WorkspaceError("OpenAI returned invalid ChatGPT credentials.")
        }
        return ChatGPTTokens(accessToken: reply.access_token, refreshToken: reply.refresh_token,
                             idToken: reply.id_token, scope: reply.scope, expiry: Date().addingTimeInterval(reply.expires_in))
    }

    private static func post(_ path: String, fields: [String: String]) async throws -> (Data, HTTPURLResponse) {
        var url = URLComponents()
        url.queryItems = fields.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        let form = (url.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
        var request = URLRequest(url: URL(string: issuer + path)!, timeoutInterval: 25)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(form.utf8)
        let (data, response) = try await URLSession.shared.data(for: request, delegate: DisallowRedirects.shared)
        guard let http = response as? HTTPURLResponse else { throw WorkspaceError("OpenAI did not return an HTTP response.") }
        return (data, http)
    }

    fileprivate static func verify(_ token: String, clientID: String, nonce: String) async throws
        -> (subject: String, email: String?) {
        let request = URLRequest(url: URL(string: issuer + "/.well-known/jwks.json")!, timeoutInterval: 20)
        let (data, response) = try await URLSession.shared.data(for: request, delegate: DisallowRedirects.shared)
        guard let response = response as? HTTPURLResponse, response.statusCode == 200,
              let keys = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let matches = keys["keys"] as? [[String: Any]] else {
            throw WorkspaceError("OpenAI’s signing keys are unavailable.")
        }
        return try validateIdentity(token, keys: matches, clientID: clientID, nonce: nonce, now: Date())
    }

    static func validateIdentity(_ token: String, keys: [[String: Any]], clientID: String, nonce: String, now: Date)
        throws -> (subject: String, email: String?) {
        let failure = WorkspaceError("OpenAI’s account identity could not be verified.")
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, let header = base64URL(parts[0]), let body = base64URL(parts[1]),
              let signature = base64URL(parts[2]),
              let jwt = (try? JSONSerialization.jsonObject(with: header)) as? [String: Any],
              jwt["alg"] as? String == "RS256", let kid = jwt["kid"] as? String, !kid.isEmpty,
              let jwk = keys.first(where: { $0["kid"] as? String == kid && $0["kty"] as? String == "RSA" &&
                  $0["alg"] as? String == "RS256" && $0["use"] as? String == "sig" }),
              let n = jwk["n"] as? String, let e = jwk["e"] as? String,
              let modulus = base64URL(n[...]), let exponent = base64URL(e[...]), modulus.count >= 256,
              let key = SecKeyCreateWithData(tlv(0x30, integer(modulus) + integer(exponent)) as CFData, [
                  kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic
              ] as CFDictionary, nil),
              SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256,
                  Data("\(parts[0]).\(parts[1])".utf8) as CFData, signature as CFData, nil),
              let claims = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              claims["iss"] as? String == issuer, claims["nonce"] as? String == nonce,
              let expiry = claims["exp"] as? Double, expiry > now.timeIntervalSince1970,
              let subject = claims["sub"] as? String, !subject.isEmpty else { throw failure }
        let audiences = (claims["aud"] as? [String]) ?? (claims["aud"] as? String).map { [$0] } ?? []
        let presenter = claims["azp"] as? String
        guard audiences.contains(clientID), (audiences.count == 1 && presenter == nil) || presenter == clientID else {
            throw failure
        }
        return (subject, claims["email"] as? String)
    }

    private static func base64URL(_ text: Substring) -> Data? {
        var value = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        value += String(repeating: "=", count: (4 - value.utf8.count % 4) % 4)
        return Data(base64Encoded: value)
    }

    private static func integer(_ data: Data) -> Data {
        var value = Data(data.drop(while: { $0 == 0 }))
        if value.isEmpty || value[0] >= 0x80 { value.insert(0, at: 0) }
        return tlv(0x02, value)
    }

    private static func tlv(_ tag: UInt8, _ data: Data) -> Data {
        var length = data.count
        if length < 128 { return Data([tag, UInt8(length)]) + data }
        var bytes: [UInt8] = []
        while length > 0 {
            bytes.insert(UInt8(truncatingIfNeeded: length), at: 0)
            length >>= 8
        }
        return Data([tag, 0x80 | UInt8(bytes.count)] + bytes) + data
    }
}
