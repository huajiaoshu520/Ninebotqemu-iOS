import Foundation

// Standalone host check. Run after generating the open preview font.
@main
enum PreviewFontTests {
    static func main() throws {
        let base = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let dir = base.appendingPathComponent("Build/font-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let ttf = base.appendingPathComponent("Build/Font/Preview.ttf")
        let digits = base.appendingPathComponent("Build/Font/Digits.ttf")
        let src = try Data(contentsOf: ttf)
        let large = try Data(contentsOf: digits)
        // Verify the generated TTF itself, including the preview baseline.
        func word(_ offset: Int) -> Int {
            (Int(src[offset]) << 8) | Int(src[offset + 1])
        }
        let records = stride(from: 12, to: 12 + 16 * word(4), by: 16)
        guard let record = records.first(where: { src[$0...].starts(with: "hhea".utf8) }) else {
            preconditionFailure("Missing horizontal metrics")
        }
        let hhea = (word(record + 8) << 16) | word(record + 10)
        precondition(word(hhea + 4) == 1040 && Int16(truncatingIfNeeded: word(hhea + 6)) == -408)
        precondition(word(hhea + 8) == 0)
        func checkDigits() {
            func u16(_ i: Int) -> Int { Int(large[i]) << 8 | Int(large[i+1]) }
            func table(_ tag: String) -> Int {
                let range = stride(from: 12, to: 12 + 16 * u16(4), by: 16)
                let entry = range.first { large[$0...].starts(with: tag.utf8) }!
                return (u16(entry+8) << 16) | u16(entry+10)
            }
            let metrics = table("hhea")
            precondition(u16(metrics+4) == 860 && Int16(truncatingIfNeeded: u16(metrics+6)) == -588)
            let advances = table("hmtx")
            let n = u16(metrics+34)
            precondition((0..<n).filter { u16(advances+4*$0) == 862 }.count >= 10)
        }
        checkDigits()
        let url = try PreviewFont.prepare(ttf: ttf, digits: digits, directory: dir)
        let rom = try Data(contentsOf: url)

        func be32(_ index: Int) -> UInt32 {
            rom[index..<(index + 4)].reduce(0) { ($0 << 8) | UInt32($1) }
        }
        func checksum(_ offset: Int, _ size: Int) -> UInt32 {
            stride(from: offset, to: offset + size, by: 4).reduce(0) { $0 &+ be32($1) }
        }
        precondition(rom.count == 16 * 1024 * 1024)
        precondition(rom.starts(with: "-rom1fs-".utf8))
        let next = (224 + src.count + 15) & ~15
        let start = next + 48
        precondition(Int(be32(8)) == (start + large.count + 15) & ~15)
        precondition(checksum(0, 512) == 0)
        for offset in stride(from: 32, to: 224, by: 32) {
            precondition(checksum(offset, 32) == 0)
        }
        precondition(rom[0x70...].starts(with: "fonts\0".utf8))
        precondition(rom[0xd0...].starts(with: "FZLTZHUNHJW.TTF\0".utf8))
        precondition(Int(be32(0xc8)) == src.count)
        precondition(rom[224..<(224 + src.count)] == src)
        precondition(Int(be32(0xc0)) == (next | 2) && be32(next) == 2)
        precondition(checksum(next, 48) == 0 && Int(be32(next+8)) == large.count)
        precondition(rom[(next+16)...].starts(with: "SegwayNumber.ttf\0".utf8))
        precondition(rom[start..<(start+large.count)] == large)
        precondition(rom[0xffafff] == 0xff && rom[0xffb000] == 0xf0 && rom.last == 0xff)

        let reused = try PreviewFont.prepare(ttf: ttf, digits: digits, directory: dir)
        precondition(reused == url)
        let differentDigits = try PreviewFont.prepare(ttf: ttf, digits: ttf, directory: dir)
        precondition(url != differentDigits && url.lastPathComponent.hasPrefix("v2-"))
        try Data().write(to: url)
        let rebuilt = try PreviewFont.prepare(ttf: ttf, digits: digits, directory: dir)
        let copy = try Data(contentsOf: rebuilt)
        precondition(copy == rom)

        let invalid = dir.appendingPathComponent("empty.ttf")
        try Data().write(to: invalid)
        for (text, numbers) in [(invalid, digits), (ttf, invalid)] {
            do {
                _ = try PreviewFont.prepare(ttf: text, digits: numbers, directory: dir)
                preconditionFailure("Empty input accepted")
            } catch PreviewFont.FontError.invalid {}
        }
        print("Dual preview fonts, ROMFS, cache recovery and input validation passed.")
    }
}
