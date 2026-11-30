import Foundation
import CryptoKit

/// What the app accepts as the address of a push relay: https always; plain http only in debug builds and only for an address on your own network (the wake-up secret must not cross a network unprotected).
enum RelayURL {
    static func clean(_ input: String, localHTTP: Bool = false) -> String? {
        var s = input.trimmingCharacters(in: .whitespaces)
        while s.hasSuffix("/") { s.removeLast() }
        guard let re = try? NSRegularExpression(pattern: #"^(https?)://([^/:?#\s]+|\[[0-9a-fA-F:]+\])(:\d{1,5})?(/[^?#\s]*)?$"#),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let scheme = Range(m.range(at: 1), in: s).map({ String(s[$0]) }), let host = Range(m.range(at: 2), in: s).map({ String(s[$0]) }) else { return nil }
        return scheme == "https" || (localHTTP && isLocal(host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")))) ? s : nil
    }
    static func isLocal(_ host: String) -> Bool {
        let h = host.lowercased()
        if h == "localhost" || h.hasSuffix(".local") || h.hasSuffix(".lan") || h.hasSuffix(".home.arpa") || h == "::1" { return true }
        let p = h.split(separator: ".").compactMap { Int($0) }
        if p.count == 4 && h.allSatisfy({ $0.isNumber || $0 == "." }) { return p[0] == 10 || p[0] == 127 || (p[0] == 192 && p[1] == 168) || (p[0] == 172 && (16...31).contains(p[1])) || (p[0] == 169 && p[1] == 254) }
        return h.contains(":") && (h.hasPrefix("fc") || h.hasPrefix("fd") || h.hasPrefix("fe80"))
    }
    /// The push relay every build uses: only the holder of the app's APNs key can push to an iPhone, and that is this relay (Info.plist, L1neDefaultRelay).
    static var defaultRelay: String { (Bundle.main.object(forInfoDictionaryKey: "L1neDefaultRelay") as? String).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) } ?? "https://push.l1ne.livenet.host" }
    /// The relay an account uses: always the default. Debug builds honour an address typed into the account (the tests point it at a relay on this computer).
    static func relay(for a: Account) -> String? {
        #if DEBUG
        if !a.pushRelay.trimmingCharacters(in: .whitespaces).isEmpty { return clean(a.pushRelay, localHTTP: true) }
        #endif
        return clean(defaultRelay)
    }
    /// The address the PBX (or your proxy) calls when a call arrives.
    static func wake(_ relay: String, _ pushId: String) -> String { relay.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/v1/wake/" + pushId }
    #if DEBUG
    static let allowLocalHTTP = true
    #else
    static let allowLocalHTTP = false
    #endif
}

/// The PBX push key (docs/PUSH.md, "One hook for the whole PBX"): the push id and the wake-up secret of an extension are SHA-1 of the key, a label and the extension. The PBX dialplan computes the same
/// values with its own SHA1() function, so it needs no list of extensions, and the relay only ever sees the derived values (never the key, never an extension number).
enum PushKey {
    static let minLength = 20            // 20 characters of a random string is more than 100 bits
    static func usable(_ key: String) -> Bool { key.trimmingCharacters(in: .whitespaces).count >= minLength }
    private static func sha1(_ s: String) -> String { Insecure.SHA1.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined() }
    static func pushId(_ key: String, extension e: String) -> String { sha1("\(key.trimmingCharacters(in: .whitespaces)):id:\(e.trimmingCharacters(in: .whitespaces))") }
    static func secret(_ key: String, extension e: String) -> String { sha1("\(key.trimmingCharacters(in: .whitespaces)):secret:\(e.trimmingCharacters(in: .whitespaces))") }
}

/// Talks to a push relay (relay/README.md). Nothing here logs an address, a token or a secret.
enum RelayClient {
    struct Registered { let pushId: String; let secret: String }
    struct Failure: Error { let gone: Bool; let text: String }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral; c.timeoutIntervalForRequest = 15; c.waitsForConnectivity = false
        return URLSession(configuration: c, delegate: NoRedirect(), delegateQueue: nil)
    }()
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }

    private static func send(_ method: String, _ url: String, secret: String? = nil, body: [String: Any]? = nil) async throws -> [String: Any] {
        guard let u = URL(string: url) else { throw Failure(gone: false, text: "The relay address is not valid.") }
        var r = URLRequest(url: u); r.httpMethod = method
        if let secret { r.setValue("Bearer " + secret, forHTTPHeaderField: "Authorization") }
        if let body { r.setValue("application/json", forHTTPHeaderField: "Content-Type"); r.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let data: Data, resp: URLResponse
        do { (data, resp) = try await session.data(for: r) } catch { throw Failure(gone: false, text: "The relay could not be reached.") }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if (200...299).contains(code) { return json }
        let why = json["error"] as? String ?? ""
        throw Failure(gone: code == 404 || code == 410, text: why.isEmpty ? "The relay answered \(code)." : "The relay says: \(why)")
    }

    private static func bodyOf(_ platform: String, _ token: String, _ sandbox: Bool, _ alertToken: String) -> [String: Any] {
        var b: [String: Any] = ["platform": platform, "token": token, "sandbox": sandbox]
        if !alertToken.isEmpty { b["alert_token"] = alertToken }
        return b
    }
    /// A new record for this phone and account. platform is "apns".
    static func register(relay: String, platform: String, token: String, sandbox: Bool, alertToken: String = "") async throws -> Registered {
        let j = try await send("POST", relay + "/v1/devices", body: bodyOf(platform, token, sandbox, alertToken))
        guard let id = j["push_id"] as? String, let s = j["secret"] as? String else { throw Failure(gone: false, text: "The relay answered in a way L1ne does not understand.") }
        return Registered(pushId: id, secret: s)
    }
    /// The phone's own id and secret (derived from the PBX push key). The same id and secret again just update the token.
    static func registerChosen(relay: String, platform: String, token: String, sandbox: Bool, id: String, secret: String, alertToken: String = "") async throws {
        var b = bodyOf(platform, token, sandbox, alertToken); b["push_id"] = id; b["secret"] = secret
        _ = try await send("POST", relay + "/v1/devices", body: b)
    }
    /// The token changed. A Failure with gone = true means the relay no longer knows this record (register again).
    static func update(relay: String, pushId: String, secret: String, platform: String, token: String, sandbox: Bool, alertToken: String = "") async throws {
        _ = try await send("PUT", relay + "/v1/devices/" + pushId, secret: secret, body: bodyOf(platform, token, sandbox, alertToken))
    }
    /// "Remove this device": the relay forgets it at once. Already gone counts as done.
    static func delete(relay: String, pushId: String, secret: String) async throws {
        do { _ = try await send("DELETE", relay + "/v1/devices/" + pushId, secret: secret) } catch let f as Failure where f.gone { }
    }
}
