import Foundation
import Darwin

/// Run the same import, ROMFS generator and QEMU used by the app without
/// installing a sample in the bundle. Pass your own compatible full image.
func run() throws {
    let args = CommandLine.arguments
    let source = URL(fileURLWithPath: args[1])
    let fontSource = URL(fileURLWithPath: args[2])
    let folder = URL(fileURLWithPath: args[3], isDirectory: true)
    let image = folder.appendingPathComponent("active.img")
    let profile = try FirmwareImport.prepare(source: source, output: image)
    let digits = fontSource.deletingLastPathComponent().appendingPathComponent("Digits.ttf")
    let font = try PreviewFont.prepare(ttf: fontSource, digits: digits, directory: folder)
    let vm = try Engine(image: image, font: font, log: nil)
    vm.bus.configureDisplay(profile)
    vm.launch()

    if args.count == 6, args[4] == "--stock" {
        try ChargeSmoke(vm: vm, folder: URL(fileURLWithPath: args[5], isDirectory: true)).runStock()
        print("PASS TFT \(profile.label) · stock speed, battery and charging")
        return
    }
    if args.count == 6, args[4] == "--charge" {
        try ChargeSmoke(vm: vm, folder: URL(fileURLWithPath: args[5], isDirectory: true)).run()
        print("PASS TFT \(profile.label) · powered and charge-only preview")
        return
    }

    let swap = args.count == 6 && args[4] == "--switch"
    try checkPanel(vm, profile: profile, requireTires: swap)
    if swap {
        for next in [URL(fileURLWithPath: args[5]), source] {
            let updated = try FirmwareImport.prepare(source: next, output: image)
            vm.bus.configureDisplay(updated)
            vm.restart(reload: true)
            try checkPanel(vm, profile: updated, requireTires: true)
        }
    }
}

func checkPanel(_ vm: Engine, profile: FirmwareImport.Profile, requireTires: Bool) throws {
    let start = ProcessInfo.processInfo.systemUptime
    var first: Double?
    var stamp: UInt64 = 0
    var pixels = [UInt32](repeating: 0, count: 854 * 480)
    var lit = 0
    var driving = false
    while ProcessInfo.processInfo.systemUptime - start < 30 {
        usleep(8_000)
        let current = tft_frame(&pixels, stamp)
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        let status = vm.bus.snapshot
        if current != stamp {
            stamp = current
            if pixels.contains(where: { ($0 & 0xFFFFFF) != 0 }) {
                if first == nil { first = elapsed }
                lit += 1
                if lit == 30, let first {
                    print(String(format:"30 non-black panel updates in %.3f s",elapsed - first))
                }
            }
        }
        if !driving, elapsed > 10, status.powered, status.connected, lit > 1 {
            vm.bus.gear("D")
            vm.bus.speed(36)
            vm.bus.preset(.regen)
            driving = true
        }
        if elapsed > 14, driving, status.powered, status.connected, status.error == nil,
           status.gearCode == 7, status.speed == 36, status.watts == -663, lit > 2, !requireTires || status.tiresReady {
            print("PASS TFT \(profile.label) · \(lit) non-black panel updates · virtual controls active")
            return
        }
    }
    throw FirmwareImport.Failure("No active panel or controller before timeout")
}
do {
    try run()
    exit(0)
} catch {
    fputs(error.localizedDescription + "\n", stderr)
    exit(1)
}
