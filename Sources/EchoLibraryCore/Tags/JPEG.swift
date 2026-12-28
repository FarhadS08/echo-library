/// The size of a JPEG picture, and whether it is the plain ("baseline") kind.
struct JPEG {
    let width: Int
    let height: Int
    let isBaseline: Bool

    init?(_ bytes: [UInt8]) {
        guard bytes.count > 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return nil }
        var at = 2
        while at + 9 < bytes.count, bytes[at] == 0xFF {
            let marker = bytes[at + 1]
            if marker == 0xFF {
                at += 1
                continue
            }  // fill byte
            if (0xC0...0xCF).contains(marker), ![0xC4, 0xC8, 0xCC].contains(marker) {
                height = bytes[at + 5..<at + 7].bigEndian
                width = bytes[at + 7..<at + 9].bigEndian
                isBaseline = marker == 0xC0
                return
            }
            at += 2 + bytes[at + 2..<at + 4].bigEndian
        }
        return nil
    }

    /// The Echo's screen shows plain pictures of up to 500 x 500 pixels safely.
    var suitsEcho: Bool { isBaseline && width > 0 && height > 0 && max(width, height) <= 500 }
}
