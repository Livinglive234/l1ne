import Foundation
import CryptoKit


/// The PBX push key (docs/PUSH.md, "One hook for the whole PBX"): the push id and the wake-up secret of an extension are SHA-1 of the key, a label and the extension. The PBX dialplan computes the same
/// values with its own SHA1() function, so it needs no list of extensions, and the relay only ever sees the derived values (never the key, never an extension number).
enum PushKey {
    static let minLength = 20            // 20 characters of a random string is more than 100 bits
    static func usable(_ key: String) -> Bool { key.trimmingCharacters(in: .whitespaces).count >= minLength }
    private static func sha1(_ s: String) -> String { Insecure.SHA1.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined() }
    static func pushId(_ key: String, extension e: String) -> String { sha1("\(key.trimmingCharacters(in: .whitespaces)):id:\(e.trimmingCharacters(in: .whitespaces))") }
    static func secret(_ key: String, extension e: String) -> String { sha1("\(key.trimmingCharacters(in: .whitespaces)):secret:\(e.trimmingCharacters(in: .whitespaces))") }
}

