// Companion for the in-process BES2003 TFT machine. These two sockets have
// no pathname, IP address or listening endpoint. Neither can reach a vehicle.
import Darwin
import Foundation

final class VirtualBus: @unchecked Sendable {
    struct Snapshot: Sendable {
        var connected = false
        var powered = false
        var error: String?
        var gearCode = 0
        var mode = ""
        var speed = 0.0
        var watts = 0
        var trip = 0.0
        var throttle = 0.0
        var brake = false
        var driving = false
        var nitroLevel = 100
        var nitroActive = false
        var canReleaseNitro = false
        var tiresReady = false
        var tireError: String?
    }

    // Queue confinement covers the parser, two streams, timing and all state.
    private let queue = DispatchQueue(label: "tft.local.bus", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private let uart: LocalPair
    private let control: LocalPair
    private let log: URL?
    private var state = Snapshot()
    private var stopped = false
    private var input: [UInt8] = []
    private var fields: [UInt8: [Field]] = [:]
    private var published: [UInt8: [UInt8]] = [:]
    private var tireSetup = TireSetup()
    private var retries = 0
    private var pendingKeys: [(Int,Double)] = []
    private var keyDown = false
    private var keyDue = 0.0
    private var powerDue: Double?
    private var nextReplay = Double.infinity
    private var bootRefresh: [Double] = []
    private var startAt = Double.infinity
    private var nextClock: Double = .infinity
    private var lastDrive = 0.0
    private var tank: (time: Double, level: Int)?
    private var speedSent: Int?
    private var gearSent: Int?
    private var tempSent: Int?
    private var isKW = false
    private var needsRideReady = false
    private var uses262Layout = false
    // The MIUI display expects a separate virtual READY indication. Keep the
    // original 2.5.17 display signals identical, including after a hot reload.
    func configureDisplay(_ profile: FirmwareImport.Profile) {
        queue.sync {
            uses262Layout = profile.uses262Layout
            needsRideReady = profile == .patch15
            published[0] = nil
        }
    }
    private var paired = false
    private var airTemp = 24
    private var charge = 85
    // Power-on reason and charger state are separate on the virtual display.
    // A parked display still runs its AP and sends data subscriptions.
    private var chargeOnly = false
    private var shutdown = false
    private var chargeMinutes = 0
    private var chargeFlags = 0
    private var sentChargeFlags = 0
    private var rangeTenths = 740
    private var distanceMetres = 16_011_000
    private var clockValue = 0
    private var front: (pressure: Int, temp: Int, bound: Bool) = (120,65,true)
    private var rear: (pressure: Int, temp: Int, bound: Bool) = (130,64,true)
    private static let gears = ["E":0, "A":3, "D":7, "S":8, "C":1, "F":2, "X1":4, "X2":5]
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    private var canReleaseNitro: Bool {
        guard state.powered, state.connected, !chargeOnly, chargeFlags == 0,
              state.mode.isEmpty, state.nitroLevel > 0, let ride = fields[0] else { return false }
        return ride.contains(Field(0xdc08e820, 8)) && ride.contains(Field(0x6618c2bc, 1))
    }
    var snapshot: Snapshot {
        queue.sync {
            var result = state
            result.canReleaseNitro = canReleaseNitro
            return result
        }
    }

    init(apLog: URL? = nil) throws {
        uart = try LocalPair()
        control = try LocalPair()
        log = apLog
    }

    // Append once to QEMU's argv and include ctl-chardev=tftctl on -machine.
    // QEMU takes ownership of the peer FDs. Do not pass them to another run.
    var qemuArguments: [String] {
        let first = log.map { "file:" + $0.path.replacingOccurrences(of: ",", with: ",,") } ?? "null"
        return ["-serial", first, "-serial", "null",
                "-chardev", "socket,id=serial2,fd=\(uart.peer)",
                "-serial", "chardev:serial2",
                "-chardev", "socket,id=tftctl,fd=\(control.peer)",
                "-serial", "null"]
    }

    func start() {
        queue.sync {
            guard timer == nil, !stopped else { return }
            uart.handedOff = true
            control.handedOff = true
            let source = DispatchSource.makeTimerSource(queue: queue)
            source.schedule(deadline: .now(), repeating: .milliseconds(15), leeway: .milliseconds(2))
            source.setEventHandler { [weak self] in self?.tick() }
            timer = source
            source.resume()
        }
    }

    func stop() {
        queue.sync {
            guard !stopped else { return }
            stopped = true
            timer?.cancel()
            timer = nil
            state.connected = false
            state.powered = false
            uart.closeLocal()
            control.closeLocal()
        }
    }

    deinit { timer?.cancel() }

    /// Invoke immediately before QEMU system_reset, including power-on after shutdown.
    func reset(chargeOnly: Bool = false) {
        queue.sync {
            guard !stopped else { return }
            // A power cycle resets the transient mode, not the selected gear.
            state = Snapshot(gearCode: state.gearCode)
            self.chargeOnly = chargeOnly
            shutdown = false
            sentChargeFlags = 0
            retries = 0
            input.removeAll()
            uart.discard()
            control.discard()
            fields.removeAll()
            published.removeAll()
            tireSetup = TireSetup()
            pendingKeys.removeAll()
            keyDown = false
            keyDue = 0
            powerDue = nil
            bootRefresh.removeAll()
            startAt = .infinity
            tank = nil
            speedSent = nil
            gearSent = nil
            tempSent = nil
        }
    }

    private func change(_ block: @escaping @Sendable (VirtualBus) -> Void) {
        queue.async { [weak self] in
            guard let self, !self.stopped else { return }
            block(self)
        }
    }

    func button(_ word: Int, hold: Bool = false) {
        guard [1,2,3,5,6,64,1024].contains(word) else { return }
        change {
            guard $0.state.powered, !$0.chargeOnly, $0.pendingKeys.count < 16 else { return }
            $0.pendingKeys.append((word, hold ? 0.85 : 0.24))
        }
    }
    func gear(_ value: String) {
        guard let gear = Self.gears[value] else { return }
        change { bus in
            if bus.state.driving { bus.zeroDrive() }
            bus.state.gearCode = gear
        }
    }
    func mode(_ value: String) {
        guard ["", "P", "R", "H"].contains(value) else { return }
        change {
            $0.state.mode = value
            $0.zeroDrive()
            if !value.isEmpty { $0.cancelNitro() }
        }
    }
    func speed(_ kmh: Double) {
        guard kmh.isFinite else { return }
        change { bus in
            guard bus.chargeFlags == 0 else { return }
            if bus.state.driving { bus.zeroDrive() }
            bus.state.speed = min(99.9, max(0, kmh))
            bus.speedSent = nil
        }
    }
    enum PowerPreset: Int, CaseIterable {
        case regen = -663, coast = 0, accelerate = 2600
    }

    /// Like the power slider, freeze the current speed and end dynamic drive.
    /// Gear, P/R/H mode and nitro are independent of simulated motor power.
    func preset(_ preset: PowerPreset) { watts(preset.rawValue) }

    func watts(_ value: Int) {
        change {
            guard $0.chargeFlags == 0 else { return }
            $0.cancelDrive()
            $0.state.watts = min(5000, max(-3000, value))
        }
    }
    func powerUnit(_ kw: Bool) { change { $0.isKW = kw } }
    func drive(throttle: Double, brake: Bool) {
        guard throttle.isFinite else { return }
        change { bus in
            guard bus.chargeFlags == 0 else { return }
            if !bus.state.driving {
                bus.lastDrive = bus.now
                bus.state.speed = min(60, bus.state.speed)
            }
            bus.state.driving = true
            bus.state.throttle = min(100, max(0, throttle))
            bus.state.brake = brake
        }
    }
    func stopDrive() { change { $0.zeroDrive(); $0.cancelNitro() } }
    func resetTrip() { change { $0.state.trip = 0 } }
    func nitro(_ active: Bool) {
        change { bus in
            guard active else { bus.cancelNitro(); return }
            guard !bus.state.nitroActive, bus.canReleaseNitro else { return }
            bus.state.nitroActive = true
            bus.tank = (bus.now, bus.state.nitroLevel)
        }
    }
    func refillNitro() {
        change { bus in
            guard bus.chargeFlags == 0, !bus.chargeOnly else { return }
            bus.cancelNitro()
            bus.state.nitroLevel = 100
        }
    }
    func charging(active: Bool, soc: Int, minutes: Int, full: Bool) {
        change { bus in
            if active && bus.chargeFlags == 0 {
                bus.zeroDrive()
                bus.cancelNitro()
                bus.state.mode = ""
            }
            bus.charge = min(100, max(0, soc))
            bus.chargeMinutes = active && !full ? min(65534, max(0, minutes)) : 0
            bus.chargeFlags = active ? (full ? 0x40 : 0x20) : 0
        }
    }
    func readings(soc: Int, range: Double, odometer: Double) {
        guard range.isFinite && odometer.isFinite else { return }
        change {
            $0.charge = min(100, max(0, soc))
            $0.rangeTenths = Int((min(999, max(0, range)) * 10).rounded())
            $0.distanceMetres = Int((min(999999, max(0, odometer)) * 1000).rounded())
        }
    }
    func temperature(_ celsius: Int) {
        change { $0.airTemp = max(-50, min(100, celsius)); $0.tempSent = nil }
    }
    func tires(front: Double, frontTemp: Int, rear: Double, rearTemp: Int) {
        guard front.isFinite && rear.isFinite else { return }
        change {
            $0.front = (Int((max(0,min(front,9.9))*50).rounded()), max(-40,min(125,frontTemp))+40, true)
            $0.rear = (Int((max(0,min(rear,9.9))*50).rounded()), max(-40,min(125,rearTemp))+40, true)
        }
    }
    func tireBinding(front: Bool, rear: Bool) {
        change { $0.front.bound = front; $0.rear.bound = rear }
    }
    func ble(_ on: Bool) { change { $0.paired = on } }
    func syncClock() { change { $0.updateClock() } }
    func powerOff() {
        change { bus in
            guard bus.state.powered else { return }
            bus.zeroDrive()
            bus.cancelNitro()
            bus.state.trip = 0
            bus.pendingKeys.removeAll()
            if bus.keyDown { bus.send(3,0x61,[0,0]); bus.keyDown = false }
            if bus.sentChargeFlags != 0 { bus.send(3,0x21,[0,0]) }
            bus.sentChargeFlags = 0
            bus.chargeFlags = 0
            bus.chargeMinutes = 0
            bus.shutdown = true
            bus.send(2,0x25,[0,0])
            bus.state.powered = false
            bus.powerDue = nil
        }
    }
    private func updateClock() {
        let date = Calendar.current.dateComponents([.hour,.minute,.second], from: Date())
        clockValue = ((date.hour ?? 0) << 16) | ((date.minute ?? 0) << 8) | (date.second ?? 0)
        nextClock = now + 60
        published[2] = nil
    }
    private func cancelDrive() {
        state.driving = false
        state.throttle = 0
        state.brake = false
    }
    private func zeroDrive() { cancelDrive(); state.speed = 0; state.watts = 0 }
    private func cancelNitro() { tank = nil; state.nitroActive = false }

    private func advance(_ t: Double) {
        if let tank {
            let used = Int(min(100, max(0,t-tank.time)*20))
            state.nitroLevel = max(0, tank.level-used)
            if state.nitroLevel == 0 { cancelNitro() }
        }
        if t >= nextClock { updateClock() }
        if t >= keyDue {
            if keyDown {
                send(3,0x61,[0,0])
                keyDown = false
                keyDue = t + 0.12
            } else if !pendingKeys.isEmpty {
                let (key,seconds) = pendingKeys.removeFirst()
                send(3,0x61,Self.le16(key))
                keyDown = true
                keyDue = t + seconds
            }
        }
        guard state.driving, t-lastDrive >= 0.065 else { return }
        let dt = min(0.4,t-lastDrive)
        lastDrive = t
        let old = state.speed
        let cmd = state.throttle/100
        let target = 60*cmd
        let speed: Double
        if state.brake { speed = max(0,old-38*dt) }
        else if old > target { speed = max(target,old-(cmd == 0 ? 6 : 10)*dt) }
        else { speed = min(target,old+(10+8*cmd)*dt) }
        if speed == 0 {
            state.watts = 0
            if !state.brake && cmd == 0 { cancelDrive() }
        } else if state.brake { state.watts = -min(1400, Int((180+43*speed).rounded())) }
        else if speed > target { state.watts = -min(180, Int((6*speed).rounded())) }
        else {
            let accel = max(0, (speed-old)/dt)
            state.watts = min(2600, Int((cmd * (300+10*speed+65*accel)).rounded()))
        }
        state.trip += (old+speed)*dt/7200
        state.speed = speed
    }

    private func tick() {
        guard !stopped, state.error == nil else { return }
        let t = now
        do {
            input += try uart.readAvailable()
            parseInput(t)
            if let at = powerDue, t >= at {
                send(2,0x25,[chargeOnly ? 3 : 1,0])
                powerDue = nil
                state.powered = true
                // The AP announces its topics before setting up the UI. Do
                // not send a bulk update inside the handshake. Resend current
                // values as the guest finishes initializing its modules.
                startAt = t+0.4
                bootRefresh = [t+2.5,t+8.7,t+18.7]
                nextReplay = t+4
                updateClock()
            }
            if state.powered {
                advance(t)
                if state.tireError == nil {
                    do {
                        try tireSetup.step(socket: control, now: t)
                        state.tiresReady = tireSetup.ready
                    } catch {
                        // The guest can announce a subscription before the AP
                        // publishes its descriptors. Check the full layout again
                        // after that boot race, never write on a partial match.
                        if retries < 6 {
                            retries += 1
                            control.discard()
                            tireSetup = TireSetup(uses262Layout: uses262Layout, start: t + 0.4 * Double(retries))
                        } else {
                            state.tireError = "此镜像的虚拟胎压不可用"
                        }
                    }
                }
                if t >= startAt {
                    if let at = bootRefresh.first, t >= at {
                        bootRefresh.removeFirst()
                        published.removeAll()
                        if chargeFlags != 0 { sentChargeFlags = 0 }
                        tempSent = nil
                        speedSent = nil
                        updateClock()
                    }
                    publish(t)
                }
            }
            try uart.flush()
        } catch {
            state.error = "QEMU 的本地仪表通道已断开"
            state.powered = false
            state.connected = false
        }
    }

    private static func le16(_ n: Int) -> [UInt8] {
        [UInt8(truncatingIfNeeded:n),UInt8(truncatingIfNeeded:n >> 8)]
    }
    private static func checksum<C: Collection>(_ bytes: C) -> Int where C.Element == UInt8 {
        ~bytes.reduce(0){$0 + Int($1)} & 0xffff
    }
    private func send(_ command: UInt8, _ index: UInt8, _ body: [UInt8], source: UInt8 = 1) {
        guard body.count <= 255 else { return }
        var data: [UInt8] = [UInt8(body.count),source,0x23,command,index]
        data += body
        let checksum = Self.le16(Self.checksum(data))
        uart.write([0x5a,0xa5]+data+checksum)
    }
    private func parseInput(_ t: Double) {
        var cursor = 0
        while cursor+9 <= input.count {
            let p = cursor
            guard input[p] == 0x5a, input[p+1] == 0xa5 else { cursor += 1; continue }
            let end = p+9+Int(input[p+2])
            if end > input.count { break }
            let sum = Int(input[end-2]) | (Int(input[end-1]) << 8)
            guard sum == Self.checksum(input[p+2..<end-2]) else { cursor += 2; continue }
            cursor = end
            guard input[p+3] == 0x23, input[p+4] == 1 else { continue }
            let body = Array(input[p+7..<end-2])
            switch (input[p+5],input[p+6]) {
            case (2,0x84) where body == [1,0]:
                send(5,0,[0x84])
                if !shutdown && !state.powered && powerDue == nil { powerDue = t+0.035 }
                state.connected = true
            case (0x91,0x84) where body == [2]:
                send(0x94,0x84,[1,0])
            case (1,0xfc):
                send(4,0xfc,[0,0])
            case (2,0xfd) where body.count >= 2 && (body.count-2)%5 == 0:
                send(5,0xfd,[body[0],0])
                subscribe(body,t)
            default: break
            }
        }
        input.removeFirst(cursor)
    }

    private func subscribe(_ body: [UInt8], _ t: Double) {
        let id = body[0]
        guard id < 4 else { return }
        var layout: [Field] = []
        var total = 0
        published[id] = nil
        fields[id] = nil
        defer {
            if id == 0 && state.nitroActive && !canReleaseNitro { cancelNitro() }
        }
        for i in stride(from:2,to:body.count,by:5) {
            let code = UInt32(body[i]) | UInt32(body[i+1])<<8 | UInt32(body[i+2])<<16 | UInt32(body[i+3])<<24
            let width = Int(body[i+4])
            guard width > 0 else { return }
            total += width
            layout.append(Field(code,width))
        }
        guard total <= 254*8 else { return }
        // 2.6.2 moves these three readings together, while the clock, ETA
        // and rated power remain on topic 2. Reject partial subscriptions.
        let readings = [Field(0xA4F6D064,8),Field(0xAC440AC5,16),Field(0xDDAA7A89,32)]
        let required: [Field]
        switch id {
        case 0: required = [Field(0x7E765289,16),Field(0x7FF07632,1),Field(0xCED8CD19,4)]
        case 1: required = [Field(0x72dd56ea,2),Field(0x42416f9f,1)] + (uses262Layout ? readings : [])
        case 2: required = [Field(0x179E08BC,24),Field(0xCF64F87E,16),Field(0x1B019A97,16)] + (uses262Layout ? [] : readings)
        case 3:
            state.tiresReady = false
            guard layout == TireSetup.original || layout == TireSetup.virtual else {
                state.tireError = "此固件没有匹配的胎压数据通道"
                return
            }
            state.tireError = nil
            retries = 0
            tireSetup = TireSetup(uses262Layout: uses262Layout, start: t+0.4)
            fields[3] = TireSetup.virtual
            return
        default: return
        }
        if required.allSatisfy({ layout.contains($0) }) { fields[id] = layout }
    }

    @discardableResult private func publishTopic(_ id: UInt8, _ values: [UInt32:Int]) -> Bool {
        guard let layout = fields[id] else { return false }
        let n = layout.reduce(0){$0+$1.width}
        var bytes = [UInt8](repeating: 0, count: 1+(n+7)/8)
        bytes[0] = id
        var offset = 0
        for field in layout {
            if let value = values[field.id], value != 0 {
                for bit in 0..<min(64, field.width) where ((value>>bit)&1) != 0 {
                    let b = offset+bit
                    bytes[1 + b/8] |= 1 << (b%8)
                }
            }
            offset += field.width
        }
        guard bytes != published[id] else { return false }
        if id == 0, gearSent != state.gearCode {
            send(3,0x1e,[0xff,0x7f])
            gearSent = state.gearCode
        }
        send(3,0xfe,bytes)
        published[id] = bytes
        return true
    }

    private func publish(_ t: Double) {
        let needsSpeed = Int((state.speed*10).rounded())
        if speedSent != needsSpeed {
            send(3,0x6c,Self.le16(needsSpeed))
            speedSent = needsSpeed
        }
        if tempSent != airTemp {
            send(0x67,0,[1,2,2,1,1,3,1,UInt8(airTemp+50)],source:9)
            tempSent = airTemp
        }
        if t >= nextReplay { published[3] = nil; nextReplay = t+4 }
        guard fields[2] != nil, !uses262Layout || fields[1] != nil else { return }
        let values: [UInt32:Int] = [
            0xA4F6D064:charge, 0xAC440AC5:rangeTenths, 0xDDAA7A89:distanceMetres,
            0xAD4A48AE:chargeMinutes, 0x179E08BC:clockValue, 0xCF64F87E:2600,
            0x1B019A97:1300, 0x72dd56ea:2, 0x42416f9f:1
        ]
        // publishTopic encodes only the fields subscribed by this firmware.
        let readingSent = publishTopic(2, values)
        let newSOCSent = uses262Layout && publishTopic(1, values)
        // Send SOC and ETA before switching the guest screen. Resend the
        // active state after the AP boot refresh, never on every timer tick.
        if sentChargeFlags != chargeFlags {
            send(3,0x21,Self.le16(chargeFlags))
            sentChargeFlags = chargeFlags
        }
        if readingSent || newSOCSent { return }
        if !uses262Layout && publishTopic(1, values) { return }
        var ride: [UInt32:Int] = [0x17b28d98:state.mode == "P" ? 1:0,0x08890246:state.mode == "R" ? 1:0,
            0x1710f8b1:state.mode == "H" ? 1:0,0xe24a9d84:paired ? 1:0]
        if state.tiresReady {
            var tires = ride
            tires[0x36F7D143] = 0
            tires[0xE52F9BCA] = front.bound ? 3:0
            tires[0xED2ECC64] = rear.bound ? 3:0
            tires[0x18CC0D78] = front.pressure
            tires[0x36FF0B70] = rear.pressure
            tires[0xD623336F] = front.temp
            tires[0x424A48ED] = rear.temp
            publishTopic(3,tires)
        }
        if needsRideReady { ride[0xB99B3395] = state.mode == "P" ? 0 : 1 }
        ride[0x7E765289] = state.watts
        ride[0x7FF07632] = isKW ? 1:0
        ride[0xCED8CD19] = state.gearCode
        ride[0x6fe56c44] = needsSpeed
        ride[0x8ced06ad] = needsSpeed
        ride[0xdc08e820] = state.nitroLevel
        ride[0x6618c2bc] = state.nitroActive ? 1:0
        if publishTopic(0,ride) { published[3] = nil }
    }
}

private enum LocalBusError: Error { case failed, layout }

private final class LocalPair {
    let local: Int32
    let peer: Int32
    var handedOff = false
    private var closed = false
    private var queued: [UInt8] = []

    init() throws {
        var sockets: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0 else {
            throw NSError(domain:NSPOSIXErrorDomain, code:Int(errno))
        }
        local = sockets[0]
        peer = sockets[1]
        var on: Int32 = 1
        guard fcntl(local,F_SETFL,O_NONBLOCK) == 0,
              setsockopt(local,SOL_SOCKET,SO_NOSIGPIPE,&on,socklen_t(MemoryLayout<Int32>.size)) == 0,
              setsockopt(peer,SOL_SOCKET,SO_NOSIGPIPE,&on,socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            throw NSError(domain:NSPOSIXErrorDomain, code:Int(errno))
        }
    }
    deinit {
        closeLocal()
        if !handedOff { Darwin.close(peer) }
    }
    func closeLocal() {
        if !closed { closed = true; Darwin.close(local) }
    }
    func write(_ bytes: [UInt8]) { queued += bytes }
    func discard() {
        queued.removeAll()
        _ = try? readAvailable()
    }
    func flush() throws {
        guard queued.count <= 65536 else { throw LocalBusError.failed }
        while !queued.isEmpty {
            let n = queued.withUnsafeBytes { raw in
                Darwin.send(local,raw.baseAddress,raw.count,0)
            }
            if n > 0 { queued.removeFirst(n) }
            else if n < 0 && errno == EINTR { continue }
            else if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) { break }
            else { throw LocalBusError.failed }
        }
    }
    func readAvailable() throws -> [UInt8] {
        var data: [UInt8] = []
        var block = [UInt8](repeating:0,count:2048)
        while data.count < 8192 {
            let n = block.withUnsafeMutableBytes { raw in
                Darwin.recv(local,raw.baseAddress,raw.count,0)
            }
            if n > 0 { data += block.prefix(n) }
            else if n < 0 && errno == EINTR { continue }
            else if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) { break }
            else { throw LocalBusError.failed }
        }
        return data
    }
}

private struct Field: Equatable {
    let id: UInt32
    let width: Int
    init(_ id: UInt32,_ width: Int) { self.id = id; self.width = width }
}

// Only the verified 11-field virtual subscription for this layout can be
// repurposed for the simulated TPMS and status lamps. No writes to flash.
private struct TireSetup {
    static let original = [
        Field(0x0E5D5F1C,16),Field(0x07DC13D6,16),Field(0x73DA89C8,16),
        Field(0x417AB3BA,16),Field(0x4E96CBE9,16),Field(0x5BB2438C,16),
        Field(0xC31BE98C,16),Field(0x6DB00E85,16),Field(0xAA4860EA,16),
        Field(0xC343DD59,16),Field(0xC34BE343,16)]
    static let virtual = [
        Field(0x17b28d98,8),Field(0x08890246,8),Field(0x1710f8b1,8),Field(0xe24a9d84,8),
        Field(0x36F7D143,16),Field(0xE52F9BCA,8),Field(0xED2ECC64,8),
        Field(0x18CC0D78,16),Field(0x36FF0B70,16),Field(0xD623336F,8),Field(0x424A48ED,8)]
    private let header: UInt32
    private let table: UInt32
    private static let originalWords = original.flatMap { [$0.id,UInt32($0.width)] }
    private static let virtualWords = virtual.flatMap { [$0.id,UInt32($0.width)] }
    private enum Stage { case pending, read, verify, done }
    private var stage = Stage.pending
    private var deadline = 0.0
    private var start: Double
    private var input: [UInt8] = []
    private var first: [UInt32]?
    private var second: [UInt32]?
    private var validHeader = false
    var ready: Bool { stage == .done }
    init(uses262Layout: Bool = false, start: Double = .infinity) {
        self.start = start
        header = uses262Layout ? 0x34044488 : 0x34035D04
        table = uses262Layout ? 0x34001CD0 : 0x34001B84
    }

    private mutating func read(_ socket: LocalPair,_ now: Double) {
        let request = String(format: "peek %08x 3\npeek %08x 16\npeek %08x 6\n", header, table, table + 64)
        socket.write(Array(request.utf8))
        validHeader = false
        first = nil
        second = nil
        deadline = now+5
    }
    mutating func step(socket: LocalPair, now: Double) throws {
        guard !ready, now >= start else { return }
        if stage == .pending {
            stage = .read
            read(socket,now)
        }
        guard now <= deadline else { throw LocalBusError.failed }
        try socket.flush()
        input += try socket.readAvailable()
        while let end = input.firstIndex(of: 10) {
            let line = String(decoding:input[..<end],as:UTF8.self)
            let components = line.split(separator:" ")
            input.removeFirst(end+1)
            guard components.count >= 3, components[0] == "peek" else { continue }
            let words = components.dropFirst(2).compactMap { UInt32($0,radix:16) }
            guard let address = UInt32(components[1], radix: 16) else { continue }
            switch address {
            case header:
                guard words.count == 3, words[0] & 0xffff == 0x6401,
                      words[1] == table, words[2] & 0xff == 11 else { throw LocalBusError.layout }
                validHeader = true
            case table: first = words
            case table + 64: second = words
            default: break
            }
        }
        guard input.count <= 4096 else { throw LocalBusError.failed }
        guard validHeader, let first, let second else { return }
        let original = first+second
        if original == Self.virtualWords {
            stage = .done
            return
        }
        guard stage == .read && original == Self.originalWords else { throw LocalBusError.layout }
        for (i,value) in Self.virtualWords.enumerated() where value != original[i] {
            let request = String(format:"poke %08x %08x\n",table + UInt32(i*4),value)
            socket.write(Array(request.utf8))
        }
        stage = .verify
        read(socket,now)
        try socket.flush()
    }
}
