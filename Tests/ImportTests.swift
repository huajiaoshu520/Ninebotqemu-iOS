import Foundation

@main
enum ImportTests {
    static func main() throws {
        let fs = FileManager.default
        let folder = fs.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fs.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fs.removeItem(at: folder) }
        let input = folder.appendingPathComponent("test.bin")
        let output = folder.appendingPathComponent("active.img")
        let marker = Data("previous image".utf8)
        try marker.write(to: output)

        func reject(_ source: URL, preserving old: Data, reason: String? = nil) throws {
            do {
                try FirmwareImport.prepare(source: source, output: output)
                fatalError("Invalid input accepted")
            } catch let error as FirmwareImport.Failure {
                if let reason {
                    precondition(error.errorDescription == reason, "Unexpected failure: \(error.localizedDescription)")
                }
                let bytes = try Data(contentsOf: output)
                precondition(bytes == old, "Rejected input changed prior image")
            }
        }
        let unsupported = "未支持的 TFT 版本 3.5.15。请选择 2.6.2、2.5.17 或 2.5.15。"
        // Reach the version check without shipping firmware or needing a valid ZIP.
        var header = Data(count: 0x80 + 22)
        header.replaceSubrange(0..<4, with: "D2X5".utf8)
        header[0x13] = 0x80
        header.replaceSubrange(0x14..<0x18, with: [0, 3, 5, 15])
        header.replaceSubrange(0x80..<0x84, with: [0x50, 0x4b, 3, 4])
        try header.write(to: input)
        try reject(input, preserving: marker, reason: unsupported)
        print("PASS rejected TFT 3.5.15 before component parsing")
        for version: [UInt8] in [[0,2,5,15], [0,2,5,17], [0,2,6,2]] {
            header.replaceSubrange(0x14..<0x18, with: version)
            try header.write(to: input)
            try reject(input, preserving: marker, reason: "固件 ZIP 目录或组件清单无效")
        }
        print("PASS all supported headers require a complete component directory")
        for invalid in [Data(), Data("D2X5".utf8), Data(repeating:0, count:16),
                        Data(repeating:0xff, count:0x1000000), Data(count:0x1000001)] {
            try invalid.write(to:input)
            try reject(input, preserving:marker)
        }
        try reject(output, preserving:marker)
        print("PASS rejected malformed data and preserved prior image")
        for name in CommandLine.arguments.dropFirst() {
            let fixture = URL(fileURLWithPath: name)
            let original = try Data(contentsOf: fixture)
            let profile = try FirmwareImport.prepare(source:fixture, output:output)
            let installed = try Data(contentsOf:output)
            let unchanged = try Data(contentsOf:fixture)
            precondition(original == unchanged && installed.count == 16 * 1024 * 1024)
            // A second import of the generated NOR must use the same
            // telemetry layout, including after an app relaunch.
            try installed.write(to: input)
            let norProfile = try FirmwareImport.prepare(source: input, output: output)
            precondition(norProfile == (profile.uses262Layout ? .rawNOR262 : .rawNOR))
            let restored = try Data(contentsOf: output)
            precondition(restored == installed)
            precondition(FirmwareImport.Profile(rawValue: norProfile.rawValue) == norProfile)
            for offset in [0x40000, 0xc0000, 0x340000, 0x380004, 0x800000] {
                var damaged = installed
                damaged[offset] ^= 1
                try damaged.write(to: input)
                try reject(input, preserving: installed)
            }
            if original.starts(with: "D2X5".utf8) {
                let is262 = original[0x16] == 6 && original[0x17] == 2
                precondition((profile == .patch262) == is262)
                var mismatch = original
                mismatch.replaceSubrange(0x14..<0x18, with: is262 ? [0,2,5,17] : [0,2,6,2])
                try mismatch.write(to: input)
                try reject(input, preserving: installed, reason: "固件组件大小与模拟器布局不匹配")
                print("PASS rejected mismatched platform for \(profile.label)")
            }
            if profile == .patch15, original.starts(with: "D2X5".utf8) {
                var relabeled = original
                relabeled[0x15] = 3
                try relabeled.write(to: input)
                try reject(input, preserving: installed, reason: unsupported)
                print("PASS rejected relabeled TFT 3.5.15 and preserved installed 2.5.15")
            }
            try Data(original.prefix(32)).write(to:input)
            try reject(input, preserving:installed)
            print("PASS user input \(profile.label)")
        }
    }
}
