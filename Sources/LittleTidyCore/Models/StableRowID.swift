import CryptoKit
import Foundation

/// Derives a deterministic 128-bit UUID from a canonical key (such as a file
/// path or domain identifier) so SwiftUI list rows get an O(1), stable `UUID`
/// identity stored once at initialization while preserving deterministic value
/// equality across rescans.
public enum StableRowID {
    public static func uuid(for key: String) -> UUID {
        let digest = SHA256.hash(data: Data(key.utf8))
        var bytes = [UInt8](repeating: 0, count: 16)
        for (index, byte) in digest.prefix(16).enumerated() {
            bytes[index] = byte
        }
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }
}
