import Foundation

// Standalone host check. Run after generating the open preview font.
@main
enum PreviewFontTests {
    static func main() throws {
        let base = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let dir = base.appendingPathComponent("Build/font-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let ttf = base.appendingPathComponent("Build/Font/Preview.ttf")
        let src = try Data(contentsOf: ttf)
        let url = try PreviewFont.prepare(ttf: ttf, directory: dir)
        let rom = try Data(contentsOf: url)

        func be32(_ index: Int) -> UInt32 {
            rom[index..<(index + 4)].reduce(0) { ($0 << 8) | UInt32($1) }
        }
        func checksum(_ offset: Int, _ size: Int) -> UInt32 {
            stride(from: offset, to: offset + size, by: 4).reduce(0) { $0 &+ be32($1) }
        }
        precondition(rom.count == 16 * 1024 * 1024)
        precondition(rom.starts(with: "-rom1fs-".utf8))
        precondition(Int(be32(8)) == (224 + src.count + 15) & ~15)
        precondition(checksum(0, 512) == 0)
        for offset in stride(from: 32, to: 224, by: 32) {
            precondition(checksum(offset, 32) == 0)
        }
        precondition(rom[0x70...].starts(with: "fonts\0".utf8))
        precondition(rom[0xd0...].starts(with: "FZLTZHUNHJW.TTF\0".utf8))
        precondition(Int(be32(0xc8)) == src.count)
        precondition(rom[224..<(224 + src.count)] == src)
        precondition(rom[0xffafff] == 0xff && rom[0xffb000] == 0xf0 && rom.last == 0xff)

        let reused = try PreviewFont.prepare(ttf: ttf, directory: dir)
        precondition(reused == url)
        try Data().write(to: url)
        let rebuilt = try PreviewFont.prepare(ttf: ttf, directory: dir)
        let copy = try Data(contentsOf: rebuilt)
        precondition(copy == rom)

        let invalid = dir.appendingPathComponent("empty.ttf")
        try Data().write(to: invalid)
        do {
            _ = try PreviewFont.prepare(ttf: invalid, directory: dir)
            preconditionFailure("Empty input accepted")
        } catch PreviewFont.FontError.invalid {}
        print("Preview font ROMFS, payload, cache recovery and input validation passed.")
    }
}
