import Foundation
import CoreGraphics
import ImageIO

/// Opt-in checks for a 854 × 480 theme with a central green charge ring.
/// Sample the actual QEMU panel, independent of the bus's requested values.
final class ChargeSmoke {
    private let vm: Engine
    private let folder: URL
    private var pixels = [UInt32](repeating: 0, count: 854 * 480)
    private var stamp: UInt64 = 0
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private let ticks = (0..<100).map { i -> Int in
        let angle = (Double(i) + 0.5) * .pi / 50
        let x = Int((426.5 + 157 * sin(angle)).rounded())
        let y = Int((234.5 - 157 * cos(angle)).rounded())
        return 854 * y + x
    }

    init(vm: Engine, folder: URL) {
        self.vm = vm
        self.folder = folder
    }

    private func save(_ name: String) throws {
        let data = pixels.withUnsafeBytes { Data($0) }
        let url = folder.appendingPathComponent(name + ".png")
        let info = CGBitmapInfo.byteOrder32Little.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue))
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: 854, height: 480, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: 854 * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: info, provider: provider, decode: nil,
                                  shouldInterpolate: false, intent: .defaultIntent),
              let output = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)
        else { throw FirmwareImport.Failure("Cannot create \(url.path)") }
        CGImageDestinationAddImage(output, image, nil)
        guard CGImageDestinationFinalize(output) else { throw FirmwareImport.Failure("Cannot save \(url.path)") }
    }

    private func matches(level: Int, off: Bool) -> Bool {
        for (i, index) in ticks.enumerated() {
            let px = pixels[index]
            let green = (px >> 8) & 255
            let lit = green > 150 && green > (px >> 16) & 255 && green > px & 255
            if lit != (i < level) { return false }
        }
        // The two red side dials disappear in charge-only mode.
        var red = 0
        for y in stride(from: 130, to: 355, by: 3) {
            for x in stride(from: 40, to: 220, by: 3) {
                for index in [854 * y + x, 854 * y + 853 - x] {
                    let px = pixels[index]
                    if (px >> 16) & 255 > 128 && (px >> 8) & 255 < 64 && px & 255 < 64 { red += 1 }
                }
            }
        }
        return off ? red == 0 : red > 150
    }

    private func capture(_ name: String, level: Int, off: Bool = false, boot: Bool = false,
                         condition: () -> Bool = { true }) throws {
        let start = now
        let initial = stamp
        var matched: TimeInterval?
        var lastCenter: [UInt32]?
        while now - start < 35 {
            Thread.sleep(forTimeInterval: 0.04)
            let status = vm.bus.snapshot
            if let error = status.error { throw FirmwareImport.Failure(error) }
            stamp = tft_frame(&pixels, stamp)
            guard stamp != initial, status.powered, status.connected, (!boot || now - start > 10),
                  matches(level: level, off: off), condition() else {
                matched = nil
                continue
            }
            // The first C-gear panel can still be mid-transition after boot.
            // Compare against a stationary panel, independent of the clock.
            if boot {
                let center = sample(170..<285)
                if center != lastCenter { lastCenter = center; matched = nil }
            }
            // QEMU does not emit duplicate frames while the panel is static.
            if matched == nil { matched = now }
            if let matched, now - matched > (boot ? 0.8 : 0.35) {
                try save(name)
                print("PASS \(name) · \(level) lit segments")
                return
            }
        }
        try save("timeout-" + name)
        throw FirmwareImport.Failure("Timed out waiting for \(name) in \(folder.path)")
    }

    private func sample(_ rows: Range<Int>) -> [UInt32] {
        rows.flatMap { y in pixels[(854 * y + 310)..<(854 * y + 544)] }
    }

    func run() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        vm.bus.gear("C")
        try capture("home", level: 0, boot: true)
        let riding = sample(170..<285)
        vm.bus.charging(active: true, soc: 39, minutes: 306, full: false)
        try capture("home-39", level: 39)
        let time39 = sample(292..<330)
        vm.bus.charging(active: true, soc: 39, minutes: 305, full: false)
        try capture("home-time", level: 39) { self.sample(292..<330) != time39 }
        vm.bus.charging(active: true, soc: 17, minutes: 294, full: false)
        try capture("home-17", level: 17)
        let time17 = sample(292..<330)
        vm.bus.charging(active: true, soc: 100, minutes: 0, full: true)
        try capture("home-full", level: 100)
        vm.bus.charging(active: false, soc: 39, minutes: 0, full: false)
        try capture("unplug", level: 0) { self.sample(170..<285) == riding }

        vm.bus.charging(active: true, soc: 39, minutes: 306, full: false)
        vm.restart(reload: false, chargeOnly: true)
        try capture("off-39", level: 39, off: true) { self.sample(292..<330) == time39 }
        vm.bus.charging(active: true, soc: 17, minutes: 294, full: false)
        try capture("off-17", level: 17, off: true) { self.sample(292..<330) == time17 }
        vm.bus.charging(active: true, soc: 100, minutes: 0, full: true)
        try capture("off-full", level: 100, off: true)
        vm.bus.charging(active: false, soc: 39, minutes: 0, full: false)
        vm.restart(reload: false)
        vm.bus.gear("C")
        try capture("restart", level: 0, boot: true) { self.sample(170..<285) == riding }
    }
}
