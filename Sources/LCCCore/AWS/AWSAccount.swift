import Foundation

/// The AWS account an access key ID belongs to, decoded offline. Key IDs of the
/// current format (fifth character from Q-Z or 2-7, i.e. the top bit set) carry
/// the account ID in bits 7-46 of the base32-decoded body; older keys do not.
/// The key ID is an identifier, not the secret; it is used here and dropped.
public enum AWSAccount {
    static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")

    public static func accountID(fromAccessKeyID keyID: String) -> String? {
        let key = keyID.trimmingCharacters(in: .whitespaces)
        guard key.count == 20, key.hasPrefix("AKIA") || key.hasPrefix("ASIA") else { return nil }
        let body = Array(key.dropFirst(4))
        guard body.allSatisfy({ alphabet.contains($0) }) else { return nil }
        // Base32-decode the first 10 characters (50 bits) into a 48-bit prefix.
        var bits: UInt64 = 0
        for character in body.prefix(10) {
            guard let index = alphabet.firstIndex(of: character) else { return nil }
            bits = (bits << 5) | UInt64(index)
        }
        let first48 = bits >> 2
        guard first48 & (1 << 47) != 0 else { return nil } // older key format
        let account = (first48 & 0x7FFF_FFFF_FF80) >> 7
        guard account < 1_000_000_000_000 else { return nil }
        return String(format: "%012llu", account)
    }

    /// "123456789012" from arn:aws:iam::123456789012:role/Name.
    public static func accountID(fromARN arn: String) -> String? {
        let parts = arn.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count >= 5, parts[0] == "arn", parts[4].count == 12, parts[4].allSatisfy(\.isNumber) else { return nil }
        return String(parts[4])
    }

    /// "1234 5678 9012", easier to read and compare.
    public static func grouped(_ account: String) -> String {
        guard account.count == 12 else { return account }
        let a = Array(account)
        return "\(String(a[0..<4])) \(String(a[4..<8])) \(String(a[8..<12]))"
    }
}
