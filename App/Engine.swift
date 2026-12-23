import Foundation
import Darwin

final class Engine: @unchecked Sendable {
    let bus: VirtualBus
    let image: URL
    let font: URL
    let log: URL?
    private var thread: Thread?
    private var bootMode: Int32 = -1
    init(image: URL, font: URL, log: URL?) throws {
        self.image = image
        self.font = font
        self.log = log
        bus = try VirtualBus(apLog: log)
    }

    func configureDisplay(_ profile: FirmwareImport.Profile, fastStart: Bool) {
        bus.configureDisplay(profile)
        // The 2.5.x family keeps its original power-on behaviour.
        bootMode = profile.uses262Layout ? (fastStart ? 1 : 0) : -1
    }

    func launch() {
        guard thread == nil else { return }
        tft_set_boot_mode(bootMode)
        bus.start()
        let thread = Thread { [self] in
            autoreleasepool {
                let first = image.path.replacingOccurrences(of: ",", with: ",,")
                let second = font.path.replacingOccurrences(of: ",", with: ",,")
                let machine = "bes2003-tft,flash0=\(first),flash1=\(second),persist=off,ctl-chardev=tftctl"
                let args = ["qemu-system-arm", "-name", "TFT Lab", "-accel", "tcg,thread=multi,tb-size=48",
                            "-M", machine, "-display", "none", "-monitor", "none", "-nic", "none",
                            "-no-user-config", "-nodefaults"] + bus.qemuArguments
                var argv = args.map {strdup($0)} + [nil]
                _ = tft_run(Int32(args.count), &argv)
                for arg in argv {free(arg)}
                bus.stop()
            }
        }
        thread.name = "TFT Lab QEMU"
        thread.stackSize = 8 * 1024 * 1024
        thread.qualityOfService = .userInitiated
        self.thread = thread
        thread.start()
    }
    func restart(reload: Bool, chargeOnly: Bool = false) {
        guard tft_ready() != 0 else { return }
        // A charge-only boot must not play a ride animation or change the preference.
        tft_set_boot_mode(chargeOnly && bootMode == 0 ? 1 : bootMode)
        bus.reset(chargeOnly: chargeOnly)
        tft_reset(reload ? 1 : 0)
    }
}
