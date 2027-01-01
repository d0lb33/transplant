// The key that says an update comes from this project. release_key.sh compiles and runs this.
//   make <public file>     makes the key, or finds it in this Mac's keychain, and writes its public half to the file
//   give                   prints the private half, for a pipe into a secret of the repository. Not to a terminal
//   sign <file> <output>   signs a file with the private half in TRANSPLANT_UPDATE_KEY, as app/transplant/Update.swift reads it
//   check <public file>    whether TRANSPLANT_UPDATE_KEY belongs to it
import CryptoKit
import Foundation
import Security

func stop(_ why: String) -> Never { FileHandle.standardError.write(Data((why + "\n").utf8)); exit(1) }
let item: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: ProcessInfo.processInfo.environment["TRANSPLANT_KEY_ITEM"] ?? "Transplant update key", kSecAttrAccount: "private"]

func kept() -> Curve25519.Signing.PrivateKey? {
    var found: CFTypeRef?
    let s = SecItemCopyMatching(item.merging([kSecReturnData: true]) { $1 } as CFDictionary, &found)
    if s == errSecItemNotFound { return nil }
    guard s == errSecSuccess, let d = found as? Data, let text = String(data: d, encoding: .utf8), let raw = Data(base64Encoded: text), let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw)
    else { stop("The key in the keychain could not be read: \(SecCopyErrorMessageString(s, nil) as String? ?? "it is damaged")") }
    return key
}
func given() -> Curve25519.Signing.PrivateKey {
    guard let text = ProcessInfo.processInfo.environment["TRANSPLANT_UPDATE_KEY"], !text.isEmpty else { stop("TRANSPLANT_UPDATE_KEY is not set") }
    guard let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)), let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else { stop("TRANSPLANT_UPDATE_KEY is not a key of release_key.sh") }
    return key
}

let a = CommandLine.arguments
switch (a.dropFirst().first, a.count) {
case ("make", 3):
    let old = kept(), key = old ?? Curve25519.Signing.PrivateKey()
    if old == nil {
        let s = SecItemAdd(item.merging([kSecValueData: Data(key.rawRepresentation.base64EncodedString().utf8), kSecAttrLabel: item[kSecAttrService]!]) { $1 } as CFDictionary, nil)
        guard s == errSecSuccess else { stop("The key could not be put in the keychain: \(SecCopyErrorMessageString(s, nil) as String? ?? "\(s)")") }
    }
    let file = URL(fileURLWithPath: a[2]), mine = key.publicKey.rawRepresentation.base64EncodedString()
    if let other = try? String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), other != mine {
        stop("\(a[2]) belongs to another key. Every app that is out there only takes updates signed with that one. Use the Mac that has it, or its copy in your password manager")
    }
    do { try Data((mine + "\n").utf8).write(to: file) } catch { stop(error.localizedDescription) }
    print(old == nil ? "Made a new key. It is in this Mac's keychain" : "This Mac's keychain has the key already")
case ("give", 2):
    if isatty(1) != 0 { stop("The key is only given to a pipe") }
    guard let key = kept() else { stop("There is no key yet") }
    FileHandle.standardOutput.write(Data(key.rawRepresentation.base64EncodedString().utf8))
case ("sign", 4):
    do {
        let data = try Data(contentsOf: URL(fileURLWithPath: a[2]))
        let out = ["update": data.base64EncodedString(), "signature": try given().signature(for: data).base64EncodedString()]
        try JSONSerialization.data(withJSONObject: out, options: [.sortedKeys]).write(to: URL(fileURLWithPath: a[3]))
    } catch { stop(error.localizedDescription) }
case ("check", 3):
    let mine = (try? String(contentsOfFile: a[2], encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    if mine != given().publicKey.rawRepresentation.base64EncodedString() { stop("The secret TRANSPLANT_UPDATE_KEY does not belong to \(a[2]), so no app would take this update") }
default: stop("Use release_key.sh")
}
