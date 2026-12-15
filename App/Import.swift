import Foundation
import CryptoKit

/// Builds a local BES2003 TFT NOR image from a compatible Ninebot TFT BIN.
/// This decoder never extracts archive paths to disk or contacts a vehicle.
enum FirmwareImport {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    private static let flashSize = 0x1000000
    private static let xip = 0x380000..<0x800000
    private static let graphics = "nuttx_a7_psram_xip.bin"
    private static let components: [String: Range<Int>] = [
        "nuttx_ota.bin": 0x40000..<(0x40000 + 0x7be4c),
        "nuttx_ap.bin": 0xc0000..<(0xc0000 + 0x24ff7c),
        "nuttx_a7.bin": 0x340000..<(0x340000 + 0x301e4),
        graphics: xip
    ]

    // These fingerprints constrain the supported board revisions without
    // shipping any OTA, AP, A7 or graphics partition in the app.
    private static let baseHashes = [
        "nuttx_ota.bin": "bed9a994480cf353e09fb76532da9bbdfa50305f5dffb5b9d9efa8a3ce75f831",
        "nuttx_ap.bin": "23ca0756da97dd932f732bb8ae9976284763ed0f92389e27aa2db4a969c96b75",
        "nuttx_a7.bin": "bb43d813c36e37d54541529eae5c1e5b031814e6be6cc369c702d7990d971b97"
    ]
    private static let norPrefixHash = "3f1a0dada46f326fef41900474e85b733051ad6fc1891f647b5f16ac1f54396c"
    private static let vectorHash = "3daacc6319950c5c8cf8daa63cf62cdb6f30010fdc282a57d0ecc0e8469e365f"

    private static func sha256(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    enum Profile: String, Sendable {
        case patch17 = "2.5.17"
        case patch15 = "2.5.15"
        case preview = "3.5.15"
        case rawNOR = "NOR"
        var label: String { self == .preview ? "3.5.15 · 试验" : rawValue }
    }
    // Partitions are defined by the local BES2003 board. No addresses are
    // taken from archive paths or firmware metadata when installing a part.
    private static let slots: [String:Range<Int>] = [
        "nuttx_ota.bin": 0x40000..<0xc0000,
        "nuttx_ap.bin": 0xc0000..<0x340000,
        "nuttx_a7.bin": 0x340000..<0x380000,
        graphics: xip
    ]

    /// Call away from the main thread, during the selected URL's security scope.
    /// The previous image remains installed if any validation fails.
    @discardableResult
    static func prepare(source: URL, output: URL) throws -> Profile {
        guard output.isFileURL,
              output.resolvingSymlinksInPath() != source.resolvingSymlinksInPath() else {
            throw Failure("请选择单独的模拟镜像保存位置")
        }
        let input = try read(source)
        let image: Data
        let profile: Profile
        if input.count == flashSize {
            // Only an emulator-compatible flash layout is accepted. The
            // second bank must be erased, including its bank switch marker.
            guard sha256(input.prefix(xip.lowerBound)) == norPrefixHash,
                  input[xip.upperBound...].allSatisfy({ $0 == 0xff }) else {
                throw Failure("NOR 镜像的基础布局与当前模拟器不符")
            }
            let count = try input.tftBE32(xip.lowerBound) + 4
            guard (68...xip.count).contains(count),
                  sha256(input[(xip.lowerBound+4)..<(xip.lowerBound+36)]) == vectorHash else {
                throw Failure("NOR 镜像的图形组件长度或向量无效")
            }
            image = input
            profile = .rawNOR
        } else {
            let raw = try input.starts(with: "D2X5".utf8) ? input : NinebotTEA().decrypt(input)
            (image, profile) = try package(raw, installed: output)
        }
        try image.write(to: output, options: .atomic)
        return profile
    }

    private static func read(_ url: URL) throws -> Data {
        guard url.isFileURL else { throw Failure("请选择本地固件文件") }
        // A user may import the same file URL again after replacing a BIN.
        var freshURL = url
        freshURL.removeAllCachedResourceValues()
        let values = try freshURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, (1...flashSize).contains(size) else {
            throw Failure("固件须为不超过 16 MiB 的普通文件")
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let data = try file.read(upToCount: size + 1), data.count == size else {
            throw Failure("文件读取不完整，请重新选择")
        }
        return data
    }

    private static func package(_ raw: Data, installed: URL) throws -> (Data, Profile) {
        guard raw.count >= 0x80 + 22, raw.starts(with: "D2X5".utf8),
              try raw.tftBE32(0x10) == 0x80, try raw.tftLE32(0x80) == 0x04034b50 else {
            throw Failure("固件容器格式不匹配")
        }
        let profile: Profile
        let code = try raw.tftBE32(0x14)
        switch code {
        case 0x00020511: profile = .patch17
        case 0x0002050f: profile = .patch15
        case 0x0003050f: profile = .preview
        default:
            throw Failure("未支持的 TFT 版本 \(code >> 16).\((code >> 8) & 255).\(code & 255)。请选择 2.5.17、2.5.15 或同布局的 3.5.15。")
        }
        let entries = try directory(raw, profile: profile)
        // Start with erased NOR. All bytes come from the user's files.
        var image = Data(repeating: 0xff, count: flashSize)
        for (name, range) in slots {
            // Three-part 3.5.15 updates omit OTA. Reuse only a locally
            // imported and independently verified OTA, never other slots.
            if name == "nuttx_ota.bin", profile == .preview, entries.count == 6,
               entries[name] == nil, entries[name+".md5"] == nil {
                guard let old = try? read(installed), old.count == flashSize,
                      let ota = components[name], sha256(old[ota]) == baseHashes[name] else {
                    throw Failure("这个 3.5.15 包缺少 OTA。请先导入兼容的 2.5.17 或 2.5.15 完整包，再导入该包。")
                }
                image.replaceSubrange(ota, with: old[ota])
                continue
            }
            guard let file = entries[name], let checksum = entries[name + ".md5"] else {
                throw Failure("缺少固件组件或其校验文件 \(name)")
            }
            let part = try file.unpack(raw)
            guard try Data(Insecure.MD5.hash(data: part)) == checksum.unpack(raw) else {
                throw Failure("组件 \(name) 的 MD5 校验失败")
            }
            if name == graphics {
                guard try part.tftBE32(0) + 4 == part.count else {
                    throw Failure("图形组件长度校验失败")
                }
                guard part.count >= 68, sha256(part[4..<36]) == vectorHash else {
                    throw Failure("TFT \(profile.rawValue) 的图形向量与 BES2003 不兼容")
                }
            } else if profile != .preview {
                guard part.count == components[name]?.count, sha256(part) == baseHashes[name] else {
                    throw Failure("TFT \(profile.rawValue) 的 \(name) 与模拟器不兼容。")
                }
            } else if name == "nuttx_a7.bin" {
                guard part.count >= 256, try part.tftBE32(0) + 4 == part.count else {
                    throw Failure("TFT \(profile.rawValue) 的 A7 组件长度不匹配")
                }
            } else {
                // BES image trailer contains the mapped flash base. Validate
                // the board family and the metadata pointer before accepting it.
                let addr = 0x28000000 + range.lowerBound
                let info = try part.tftLE32(12)
                guard part.count >= 256, part.count % 4 == 0,
                      try part.tftLE32(4) == 0x40000, try part.tftLE32(8) == 0,
                      info >= addr+16, info < addr + part.count - 8,
                      try part.tftLE32(part.count-8) == 0xbe57341d,
                      try part.tftLE32(part.count-4) == addr else {
                    throw Failure("TFT \(profile.rawValue) 的 \(name) 与 BES2003 分区不匹配")
                }
            }
            let end = range.lowerBound + part.count
            image.replaceSubrange(range.lowerBound..<end, with: part)
        }
        return (image, profile)
    }

    private struct Member {
        let method: Int
        let crc: Int
        let length: Int
        let compressed: Range<Int>

        func unpack(_ raw: Data) throws -> Data {
            let data: Data
            if method == 0 {
                guard compressed.count == length else { throw Failure("未压缩组件长度无效") }
                data = raw.subdata(in: compressed)
            } else {
                // ZIP member DEFLATE has no RFC 1950 header. The fixed output
                // bounds were checked against the firmware layout in directory().
                var stream = z_stream()
                guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
                    throw Failure("无法启动解压器")
                }
                defer { inflateEnd(&stream) }
                var result = Data(count: length + 1)
                let status: Int32 = raw.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
                    result.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
                        stream.next_in = UnsafeMutablePointer(mutating: src.bindMemory(to: Bytef.self).baseAddress!.advanced(by: compressed.lowerBound))
                        stream.avail_in = uInt(compressed.count)
                        stream.next_out = dst.bindMemory(to: Bytef.self).baseAddress!
                        stream.avail_out = uInt(dst.count)
                        return inflate(&stream, Z_FINISH)
                    }
                }
                guard status == Z_STREAM_END, stream.total_out == length, stream.total_in == compressed.count else {
                    throw Failure("固件组件解压失败或长度不符")
                }
                result.removeLast()
                data = result
            }
            let actual = data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                crc32(0, bytes.bindMemory(to: Bytef.self).baseAddress, uInt(bytes.count))
            }
            guard actual == crc else { throw Failure("固件组件 CRC 校验失败") }
            return data
        }
    }

    // Only known component/checksum pairs are permitted. Central-directory offsets
    // are relative to the embedded archive, not the beginning of the D2X5 file.
    private static func directory(_ raw: Data, profile: Profile) throws -> [String: Member] {
        let invalid = Failure("固件 ZIP 目录或组件清单无效")
        let base = 0x80
        let lower = max(base, raw.count - 22 - 65535 - 7)
        var end: Int?
        for pos in stride(from: raw.count - 22, through: lower, by: -1) where raw[pos] == 0x50 {
            guard try raw.tftLE32(pos) == 0x06054b50 else { continue }
            let after = pos + 22 + (try raw.tftLE16(pos + 20))
            if (0...7).contains(raw.count - after), raw[after...].allSatisfy({ $0 == 0 }) {
                end = pos
                break
            }
        }
        guard let eocd = end else {throw invalid}
        let count = try raw.tftLE16(eocd+10)
        guard count == 8 || (profile == .preview && count == 6),
              try raw.tftLE32(eocd + 4) == 0,
              try raw.tftLE16(eocd + 8) == count, try raw.tftLE16(eocd + 10) == count else { throw invalid }
        let central = base + (try raw.tftLE32(eocd + 16))
        guard central + (try raw.tftLE32(eocd + 12)) == eocd else { throw invalid }
        var cursor = central
        var entries: [String: Member] = [:]
        var used: [Range<Int>] = []
        for _ in 0..<count {
            guard cursor + 46 <= eocd, try raw.tftLE32(cursor) == 0x02014b50,
                  try raw.tftLE16(cursor + 34) == 0 else { throw invalid }
            let flags = try raw.tftLE16(cursor + 8)
            let method = try raw.tftLE16(cursor + 10)
            let crc = try raw.tftLE32(cursor + 16)
            let compressed = try raw.tftLE32(cursor + 20)
            let length = try raw.tftLE32(cursor + 24)
            let n = try raw.tftLE16(cursor + 28)
            let names = (cursor + 46)..<(cursor + 46 + n)
            let next = try names.upperBound + raw.tftLE16(cursor + 30) + raw.tftLE16(cursor + 32)
            guard next <= eocd, n > 0, n <= 64, compressed > 0, flags & ~0x080e == 0,
                  method == 8 || method == 0, let name = String(data: raw[names], encoding: .ascii),
                  entries[name] == nil else { throw invalid }
            let isDigest = name.hasSuffix(".md5")
            let key = isDigest ? String(name.dropLast(4)) : name
            guard let slot = (profile == .patch17 ? components : slots)[key] else { throw invalid }
            let limit = isDigest ? 16 : slot.count
            guard (!isDigest && (name == graphics || profile != .patch17) ? (8...limit).contains(length) : length == limit) else {
                throw Failure("固件组件大小与模拟器布局不匹配")
            }

            let local = base + (try raw.tftLE32(cursor + 42))
            guard local + 30 + n <= central, try raw.tftLE32(local) == 0x04034b50,
                  try raw.tftLE16(local + 6) == flags, try raw.tftLE16(local + 8) == method,
                  try raw.tftLE16(local + 26) == n, raw[names] == raw[(local+30)..<(local+30+n)] else { throw invalid }
            let first = local + 30 + n + (try raw.tftLE16(local + 28))
            let last = first + compressed
            guard last <= central else { throw invalid }
            var metadata = local + 14
            var occupiedEnd = last
            if flags & 8 != 0 {
                metadata = try raw.tftLE32(last) == 0x08074b50 ? last + 4 : last
                occupiedEnd = metadata + 12
            }
            guard occupiedEnd <= central, try raw.tftLE32(metadata) == crc,
                  try raw.tftLE32(metadata + 4) == compressed, try raw.tftLE32(metadata + 8) == length,
                  !used.contains(where: { $0.overlaps(local..<occupiedEnd) }) else { throw invalid }
            used.append(local..<occupiedEnd)
            entries[name] = Member(method: method, crc: crc, length: length, compressed: first..<last)
            cursor = next
        }
        guard cursor == eocd else { throw invalid }
        return entries
    }
}

private extension Data {
    func tftLE16(_ i: Int) throws -> Int {
        guard i >= 0, i + 2 <= count else { throw FirmwareImport.Failure("固件文件截断") }
        return withUnsafeBytes { Int(UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: i, as: UInt16.self))) }
    }
    func tftLE32(_ i: Int) throws -> Int {
        guard i >= 0, i + 4 <= count else { throw FirmwareImport.Failure("固件文件截断") }
        return withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: i, as: UInt32.self))) }
    }
    func tftBE32(_ i: Int) throws -> Int {
        guard i >= 0, i + 4 <= count else { throw FirmwareImport.Failure("固件文件截断") }
        return withUnsafeBytes { Int(UInt32(bigEndian: $0.loadUnaligned(fromByteOffset: i, as: UInt32.self))) }
    }
}
