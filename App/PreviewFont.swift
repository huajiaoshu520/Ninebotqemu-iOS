import Foundation
import CryptoKit

/// Constructs the emulated board's second NOR from two open TrueType faces.
/// Nothing is read from an actual vehicle or from a bundled flash image.
enum PreviewFont {
    enum FontError: LocalizedError {
        case missing, invalid
        var errorDescription: String? {
            switch self {
            case .missing: return "缺少预览字库，请重新构建应用。"
            case .invalid: return "预览字体格式或大小无效。"
            }
        }
    }

    private static let flashSize = 16 * 1024 * 1024
    private static let calibration = flashSize - 5 * 4096
    private static let payload = 0xe0
    private static let digitsName = "SegwayNumber.ttf" // Guest lookup name only.
    private static func align(_ value: Int) -> Int { (value + 15) & ~15 }
    private static func header(_ name: String) -> Int { 16 + align(name.utf8.count + 1) }

    static func prepare() throws -> URL {
        guard let ttf = Bundle.main.url(forResource: "Preview", withExtension: "ttf"),
              let digits = Bundle.main.url(forResource: "Digits", withExtension: "ttf") else {
            throw FontError.missing
        }
        return try prepare(ttf: ttf, digits: digits, directory: URL.applicationSupportDirectory)
    }

    private static func readFace(_ url: URL) throws -> Data {
        let font = try Data(contentsOf: url, options: .mappedIfSafe)
        guard (12...calibration-payload).contains(font.count),
              font.starts(with: [0, 1, 0, 0]) else { throw FontError.invalid }
        return font
    }

    static func prepare(ttf: URL, digits: URL, directory: URL) throws -> URL {
        let font = try readFace(ttf)
        let numbers = try readFace(digits)
        let next = align(payload + font.count)
        let size = align(next + header(digitsName) + numbers.count)
        guard size <= calibration else { throw FontError.invalid }
        let store = directory.appendingPathComponent("PreviewFont", isDirectory: true)
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        // Never reuse the old single-face cache or a partially written image.
        let version = [font, numbers].map { face in
            SHA256.hash(data: face).map { String(format: "%02x", $0) }.joined()
        }.joined(separator: "-")
        let target = store.appendingPathComponent("v2-" + version + ".img")
        if (try? target.resourceValues(forKeys: [.fileSizeKey]).fileSize) != flashSize {
            try makeImage(font, numbers, next, size).write(to: target, options: .atomic)
        }
        return target
    }

    private static func makeImage(_ font: Data, _ numbers: Data, _ next: Int, _ volumeSize: Int) -> Data {
        // ROMFS uses 16-byte alignment, big-endian offsets and two's-complement
        // checksums over each inode header and the first 512 bytes of the volume.
        let padded = (volumeSize + 1023) & ~1023
        var image = Data(repeating: 0, count: padded)
        func put(_ index: Int, _ word: Int) {
            let v = UInt32(truncatingIfNeeded: word)
            for n in 0..<4 { image[index+n] = UInt8(truncatingIfNeeded: v >> (24-8*n)) }
        }
        func text(_ index: Int, _ string: String) {
            image.replaceSubrange(index..<(index+string.utf8.count), with: string.utf8)
        }
        func checksum(_ start: Int, _ count: Int) {
            var sum: UInt32 = 0
            for i in stride(from: start, to: start+count, by: 4) {
                var word: UInt32 = 0
                for j in 0..<4 { word = word << 8 | UInt32(image[i+j]) }
                sum &+= word
            }
            put(start+12, -Int(sum))
        }
        func node(_ offset: Int, _ next: Int, _ info: Int, _ name: String, size: Int = 0) {
            put(offset, next)
            put(offset+4, info)
            put(offset+8, size)
            text(offset+16, name)
            checksum(offset, header(name))
        }

        text(0, "-rom1fs-")
        put(8, volumeSize)
        text(16, "NinebotPreview")
        node(0x20, 0x40|9, 0x20, ".")
        node(0x40, 0x60, 0x20, "..")
        node(0x60, 9, 0x80, "fonts")
        node(0x80, 0xa0, 0x60, ".")
        node(0xa0, 0xc0, 0x20, "..")
        // The fixed guest names refer to TFT Preview and TFT Digits. A 16-byte
        // filename needs another 16-byte block for its terminating NUL.
        node(0xc0, next | 2, 0, "FZLTZHUNHJW.TTF", size: font.count)
        image.replaceSubrange(payload..<(payload+font.count), with: font)
        node(next, 2, 0, digitsName, size: numbers.count)
        let start = next + header(digitsName)
        image.replaceSubrange(start..<(start+numbers.count), with: numbers)
        checksum(0, 512)
        image.append(Data(repeating: 0xff, count: flashSize-padded))

        // The virtual NOR's read calibration sector uses alternating bit patterns.
        let words = [0xf0f0f0f0, 0xa5a5a5a5, 0xff00ff00, 0xaa55aa55,
                     0x00ff00ff, 0x55aa55aa, 0x00ff00ff, 0x55aa55aa,
                     0x0000ffff, 0x0000ffff, 0x5555aaaa, 0x5555aaaa]
        for (i, word) in words.enumerated() { put(calibration + i*4, word) }
        return image
    }
}
