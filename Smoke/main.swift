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
    let bootTest = args.count == 5 && args[4] == "--boot"
    let log = folder.appendingPathComponent("ap.log")
    if bootTest && !profile.uses262Layout {
        throw FirmwareImport.Failure("Boot preference test requires TFT 2.6.2")
    }
    let vm = try Engine(image: image, font: font, log: bootTest ? log : nil)
    vm.configureDisplay(profile, fastStart: true)
    vm.launch()
    if bootTest {
        try checkBootModes(vm, profile: profile, log: log)
        return
    }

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
            vm.configureDisplay(updated, fastStart: true)
            vm.restart(reload: true)
            try checkPanel(vm, profile: updated, requireTires: true)
        }
    }
}

/// Require the guest's own movie decoder to complete, not just a changed switch.
func checkBootModes(_ vm: Engine, profile: FirmwareImport.Profile, log: URL) throws {
    var offset = 0
    for (index, pair) in [(true, false), (false, false), (false, true), (false, false), (true, false)].enumerated() {
        let (fast, parked) = pair
        if index != 0 {
            vm.bus.charging(active: parked, soc: 73, minutes: 120, full: false)
            vm.configureDisplay(profile, fastStart: fast)
            vm.restart(reload: false, chargeOnly: parked)
        }
        let mode = fast || parked ? 1 : 0
        let deadline = ProcessInfo.processInfo.systemUptime + 35
        var success = false
        while ProcessInfo.processInfo.systemUptime < deadline {
            usleep(200_000)
            guard let data = try? Data(contentsOf: log) else { continue }
            let serial = String(decoding: data.dropFirst(offset), as: UTF8.self)
            // AP notices can interrupt an A7 line mid-word on the shared UART.
            let text = serial.replacingOccurrences(
                of: #"\[\s*\d+\.\d+\] \[NOTICE\] \[ap\] [^\n]*\n"#,
                with: "", options: .regularExpression)
            let started = text.contains("play_anim_function: play start")
            let ended = text.contains("play_anim_function: play end:0")
            guard text.contains("init anim_mode: \(mode)"),
                  text.contains("power_on_mode_value :\(parked ? 3 : 1)"),
                  text.contains("boot_anim_status:2"), vm.bus.snapshot.powered else { continue }
            guard started == (mode == 0), ended == (mode == 0) else {
                throw FirmwareImport.Failure("Unexpected movie playback at step \(index + 1)")
            }
            offset = data.count
            print("PASS boot \(index + 1) fast=\(fast) parked=\(parked) movie=\(ended)")
            success = true
            break
        }
        guard success else { throw FirmwareImport.Failure("Boot step \(index + 1) timed out") }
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
    let s = vm.bus.snapshot
    throw FirmwareImport.Failure("Panel timeout: frames=\(lit) powered=\(s.powered) connected=\(s.connected) tires=\(s.tiresReady) gear=\(s.gearCode) speed=\(s.speed) watts=\(s.watts)")
}
do {
    try run()
    exit(0)
} catch {
    fputs(error.localizedDescription + "\n", stderr)
    exit(1)
}
