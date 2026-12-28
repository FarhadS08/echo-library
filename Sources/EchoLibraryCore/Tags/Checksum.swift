import CryptoKit

enum Checksum {
    /// 32 letters are plenty to tell songs apart.
    static func hex(_ bytes: [UInt8]) -> String {
        SHA256.hash(data: bytes).prefix(16).map { String($0 >> 4, radix: 16) + String($0 & 15, radix: 16) }.joined()
    }
}
