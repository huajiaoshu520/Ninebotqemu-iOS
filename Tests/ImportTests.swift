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

        func reject(_ source: URL, preserving old: Data) throws {
            do {
                try FirmwareImport.prepare(source: source, output: output)
                fatalError("Invalid input accepted")
            } catch is FirmwareImport.Failure {
                let bytes = try Data(contentsOf: output)
                precondition(bytes == old, "Rejected input changed prior image")
            }
        }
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
            try Data(original.prefix(32)).write(to:input)
            try reject(input, preserving:installed)
            print("PASS user input \(profile.label)")
        }
    }
}
