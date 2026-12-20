import Foundation
import Darwin

final class Engine: @unchecked Sendable {
    let bus: VirtualBus
    let image: URL
    let font: URL
    let log: URL?
    private var thread: Thread?
    init(image: URL, font: URL, log: URL?) throws {
        self.image = image
        self.font = font
        self.log = log
        bus = try VirtualBus(apLog: log)
    }

    func launch() {
        guard thread == nil else { return }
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
        bus.reset(chargeOnly: chargeOnly)
        tft_reset(reload ? 1 : 0)
    }
}
