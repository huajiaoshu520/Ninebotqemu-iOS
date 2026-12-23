import Foundation

/// Exercise the ride controls without a guest, timers, or a firmware file.
@main
enum RideTests {
    static func main() throws {
        let bus = try VirtualBus()
        let gears = [("E", 0), ("A", 3), ("C", 1), ("D", 7),
                     ("F", 2), ("S", 8), ("X1", 4), ("X2", 5)]
        for (gear, code) in gears {
            bus.gear(gear)
            for mode in ["", "P", "R", "H"] {
                bus.mode(mode)
                func checkSelection() {
                    let s = bus.snapshot
                    precondition(s.gearCode == code && s.mode == mode, "Lost \(gear) / \(mode)")
                }
                checkSelection()
                for speed in [0.0, 36.0, 78.5] {
                    bus.speed(speed)
                    for preset in VirtualBus.PowerPreset.allCases {
                        bus.preset(preset)
                        checkSelection()
                        let s = bus.snapshot
                        precondition(s.watts == preset.rawValue && s.speed == speed)
                    }
                }
                bus.drive(throttle: 70, brake: false)
                checkSelection()
                bus.drive(throttle: 0, brake: true)
                checkSelection()
                let speed = bus.snapshot.speed
                bus.preset(.regen)
                let frozen = bus.snapshot
                precondition(!frozen.driving && !frozen.brake && frozen.throttle == 0)
                precondition(frozen.watts == -663 && frozen.speed == speed)
                checkSelection()
                bus.watts(850)
                bus.powerUnit(true)
                bus.resetTrip()
                bus.refillNitro()
                bus.nitro(true)
                bus.nitro(false)
                bus.stopDrive()
                bus.ble(true)
                bus.syncClock()
                bus.readings(soc: 74, range: 80, odometer: 2231)
                bus.temperature(27)
                bus.tires(front: 2.2, frontTemp: 22, rear: 2.4, rearTemp: 24)
                bus.tireBinding(front: true, rear: true)
                checkSelection()
            }
            bus.charging(active: true, soc: 30, minutes: 90, full: false)
            bus.preset(.accelerate)
            precondition(bus.snapshot.gearCode == code && bus.snapshot.watts == 0)
            bus.charging(active: false, soc: 40, minutes: 0, full: false)
            bus.reset()
            precondition(bus.snapshot.gearCode == code)
        }
        print("PASS 8 gears × 4 modes × 3 speeds × 3 power presets, ride controls, charge and restart")
    }
}
