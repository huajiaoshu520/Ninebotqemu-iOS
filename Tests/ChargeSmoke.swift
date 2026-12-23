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

    private func capture(_ name: String, level: Int? = nil, off: Bool = false, boot: Bool = false,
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
                  level.map({ matches(level: $0, off: off) }) ?? true, condition() else {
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
                print("PASS \(name)")
                return
            }
        }
        try save("timeout-" + name)
        throw FirmwareImport.Failure("Timed out waiting for \(name) in \(folder.path)")
    }

    private func sample(_ rows: Range<Int>) -> [UInt32] {
        rows.flatMap { y in pixels[(854 * y + 310)..<(854 * y + 544)] }
    }

    // Check the rendered stock panel, not just the readings the host requested.
    // Separate runs of white columns catch overlapping digits, including 100%.
    private func stockDigits(_ count: Int) -> Bool {
        var first = 480, last = 0, runs = 0
        var previous = false
        for x in 308...546 {
            var white = false
            for y in 176...305 {
                let p = pixels[854 * y + x]
                if (p >> 16) & 255 >= 190 && (p >> 8) & 255 >= 190 && p & 255 >= 190 {
                    first = min(first, y)
                    last = max(last, y)
                    white = true
                }
            }
            if white && !previous { runs += 1 }
            previous = white
        }
        return runs == count && last - first > 95 && abs(first + last - 479) <= 6
    }

    private func greenPixels(_ xs: Range<Int>, y: Int) -> Int {
        xs.filter { x in
            let p = pixels[854 * y + x]
            return (p >> 16) & 255 < 100 && (p >> 8) & 255 > 150 && p & 255 < (p >> 8) & 255
        }.count
    }

    // Exclude the changing segments of the two outer rings.
    private func gearPixels() -> [UInt32] {
        (133..<159).flatMap { y in pixels[(854*y + 365)..<(854*y + 490)] }
    }

    private func checkPowerPresets() throws {
        let bus = vm.bus
        func settle() {
            // A static dashboard may emit no new frame for identical readings.
            let start = now
            repeat {
                Thread.sleep(forTimeInterval: 0.04)
                stamp = tft_frame(&pixels, stamp)
            } while now - start < 0.6
        }
        for gear in ["D", "E", "A", "C", "F", "S", "X1", "X2"] {
            let speed: Double = gear == "E" ? 0 : 36
            bus.gear(gear)
            bus.speed(speed)
            bus.watts(1000)
            // Wait out the firmware's own gear and speed transitions before
            // using the rendered badge and digits as a comparison baseline.
            let start = now
            repeat {
                settle()
                let previous = gearPixels()
                let previousDigits = sample(170..<305)
                settle()
                if previous == gearPixels(), previousDigits == sample(170..<305),
                   stockDigits(speed == 0 ? 1 : 2) { break }
                guard now - start < 6 else {
                    try save("unstable-\(gear)")
                    throw FirmwareImport.Failure("Unstable reference panel for \(gear)")
                }
            } while true
            try save("power-\(gear)-before")
            let before = bus.snapshot
            let badge = gearPixels()
            let digits = sample(170..<305)
            for preset in VirtualBus.PowerPreset.allCases {
                bus.preset(preset)
                settle()
                let current = bus.snapshot
                guard current.connected, current.powered, current.error == nil,
                      current.gearCode == before.gearCode, current.mode == before.mode,
                      current.speed == speed, current.watts == preset.rawValue,
                      !current.driving, gearPixels() == badge, sample(170..<305) == digits else {
                    try save("failed-\(gear)-\(preset)")
                    throw FirmwareImport.Failure("Gear or speed changed during \(gear) \(preset)")
                }
                if gear == "D" { try save("power-D-\(preset)") }
            }
            print("PASS power presets, gear \(gear), speed \(speed)")
        }
    }

    private func checkNitro() throws {
        let bus = vm.bus
        let idleGear = gearPixels()
        bus.nitro(true)
        try capture("nitro-idle") {
            let s = bus.snapshot
            return s.nitroActive && s.nitroLevel < 100 && s.speed == 0 &&
                gearPixels() == idleGear && self.stockDigits(1)
        }
        bus.nitro(false)
        let remaining = bus.snapshot.nitroLevel
        guard !bus.snapshot.nitroActive, remaining > 0 else {
            throw FirmwareImport.Failure("Stopping nitro did not preserve the remaining level")
        }
        for mode in ["P", "R", "H"] {
            bus.mode(mode)
            bus.nitro(true)
            let s = bus.snapshot
            guard !s.canReleaseNitro, !s.nitroActive, s.nitroLevel == remaining else {
                throw FirmwareImport.Failure("Unexpected nitro release in \(mode)")
            }
        }
        bus.mode("")
        bus.gear("D")
        bus.speed(36)
        try capture("nitro-ready") { self.stockDigits(2) && gearPixels() != idleGear }
        let ridingGear = gearPixels()
        bus.nitro(true)
        try capture("nitro-ride") {
            let s = bus.snapshot
            return s.nitroActive && s.speed == 36 && s.nitroLevel < remaining &&
                gearPixels() == ridingGear && self.stockDigits(2)
        }
        try capture("nitro-empty") {
            let s = bus.snapshot
            return !s.nitroActive && s.nitroLevel == 0 && !s.canReleaseNitro
        }
        bus.nitro(true)
        let empty = bus.snapshot
        guard !empty.nitroActive, empty.nitroLevel == 0, empty.speed == 36 else {
            throw FirmwareImport.Failure("An empty tank must not restart or refill on release")
        }
        bus.refillNitro()
        let full = bus.snapshot
        guard full.nitroLevel == 100, full.canReleaseNitro, !full.nitroActive else {
            throw FirmwareImport.Failure("Manual refill should leave nitro inactive")
        }
    }

    func runStock() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try capture("stock-home", boot: true) {
            self.vm.bus.snapshot.tiresReady && self.stockDigits(1)
        }
        let baseline = sample(170..<305)
        try checkNitro()
        try checkPowerPresets()
        vm.bus.gear("F")
        vm.bus.speed(36)
        vm.bus.watts(1490)
        vm.bus.readings(soc: 76, range: 88, odometer: 2391)
        try capture("stock-ride") {
            self.stockDigits(2) && (119...124).contains(self.greenPixels(347..<507, y: 456))
        }
        vm.bus.charging(active: true, soc: 39, minutes: 306, full: false)
        try capture("stock-39") {
            self.stockDigits(2) && (59...65).contains(self.greenPixels(347..<507, y: 456))
                && self.greenPixels(580..<620, y: 240) > 15
        }
        vm.bus.charging(active: true, soc: 100, minutes: 0, full: true)
        try capture("stock-full") {
            self.stockDigits(3) && self.greenPixels(347..<507, y: 456) > 155
                && self.greenPixels(230..<275, y: 240) > 15
        }
        vm.bus.charging(active: false, soc: 65, minutes: 0, full: false)
        try capture("stock-unplug") { self.sample(170..<305) == baseline }
        vm.bus.charging(active: true, soc: 17, minutes: 294, full: false)
        vm.restart(reload: false, chargeOnly: true)
        try capture("stock-off-17") {
            self.stockDigits(2) && self.greenPixels(347..<507, y: 456) == 0
                && self.greenPixels(500..<570, y: 370) > 10
        }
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
