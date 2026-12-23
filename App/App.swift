import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Combine

@main
struct TFTLab: App {
    @StateObject private var panel = Panel()
    var body: some Scene {
        WindowGroup {
            Console(store:panel)
                .preferredColorScheme(.dark)
                .task { await panel.open() }
                .onOpenURL { url in Task { await panel.importFile(url) } }
        }
    }
}

@MainActor final class Panel: ObservableObject {
    @Published var state = VirtualBus.Snapshot()
    @Published var loading = true
    @Published var name = ""
    var hasFirmware: Bool { engine != nil }
    @Published var firmwareProfile = FirmwareImport.Profile.patch17
    private let profileKey = "localFirmwareProfile"
    @Published var fastStart = UserDefaults.standard.object(forKey: "fastStart262") as? Bool ?? true {
        didSet { UserDefaults.standard.set(fastStart, forKey: "fastStart262") }
    }
    @Published var error: String?
    @Published private(set) var mode = ""
    @Published private(set) var gear = "E"
    @Published var hold = false
    @Published var isKW = false
    @Published var ble = false
    @Published var off = false
    enum ChargeMode { case unplugged, running, parked }
    @Published private(set) var chargeMode: ChargeMode = .unplugged
    @Published private(set) var batteryPercent = 85
    @Published private(set) var chargeMinutes = 306
    @Published private(set) var advancingCharge = false
    private var nextChargeStep = 0.0
    var canCharge: Bool { usable || (off && !loading && tft_ready() != 0) }
    var plugged: Bool { chargeMode != .unplugged }
    @Published var revision = 0
    @Published var input = Entry()
    private(set) var engine: Engine?
    var bus: VirtualBus? { engine?.bus }
    private let base = URL.applicationSupportDirectory
    private var image: URL { base.appendingPathComponent("active.img") }
    private var hasStarted = false
    private var pending: URL?
    private let key = "localFirmwareName"
    var usable: Bool { !loading && !off && state.powered && tft_ready() != 0 }
    struct Entry {
        var soc = "85", range = "74", odo = "16011", temp = "24"
        var front = "2.4", rear = "2.6", fTemp = "25", rTemp = "24"
        var frontLinked = true, rearLinked = true
    }

    func open() async {
        guard !hasStarted else {return}
        hasStarted = true
        do {
            try FileManager.default.createDirectory(at:base, withIntermediateDirectories:true)
            var values = URLResourceValues()
            var folder = base
            values.isExcludedFromBackup = true
            try? folder.setResourceValues(values)
            if let first=pending {
                pending=nil
                do { try await install(first) }
                catch { self.error=error.localizedDescription }
            }
            // Resume only profiles the importer still supports. An obsolete
            // cached image must never be treated as a different TFT version.
            if engine == nil, let stored = UserDefaults.standard.string(forKey:key),
               let version = UserDefaults.standard.string(forKey:profileKey),
               let profile = FirmwareImport.Profile(rawValue:version),
               (try? image.resourceValues(forKeys:[.fileSizeKey]).fileSize) == 0x1000000 {
                name = stored
                firmwareProfile = profile
                try await startEngine()
            }
        } catch { self.error = error.localizedDescription }
        loading = false
        if let queued = pending {pending=nil;await importFile(queued)}
    }
    func importFile(_ url:URL) async {
        if !hasStarted || loading {pending=url;return}
        loading=true
        do {
            try await install(url)
        } catch { self.error = error.localizedDescription }
        loading=false
        if let queued=pending {pending=nil;await importFile(queued)}
    }
    private func install(_ url:URL) async throws {
        let output=image
        let access=url.startAccessingSecurityScopedResource()
        defer { if access {url.stopAccessingSecurityScopedResource()} }
        // A Files handoff can arrive between Thread.start and qemu_init.
        if engine != nil {
            for _ in 0..<200 {
                if tft_ready() != 0 {break}
                try await Task.sleep(for:.milliseconds(50))
            }
            guard tft_ready() != 0 else {throw FirmwareImport.Failure("模拟器初始化超时，请重新启动应用后再试")}
        }
        let profile = try await Task.detached(priority:.userInitiated) {
            var result:FirmwareImport.Profile?
            var coordination: NSError?
            var failure: Error?
            NSFileCoordinator().coordinate(readingItemAt:url,options:.withoutChanges,error:&coordination) { readable in
                do { result = try FirmwareImport.prepare(source:readable,output:output) }
                catch { failure=error }
            }
            if let failure {throw failure}
            if let coordination {throw coordination}
            guard let result else {throw FirmwareImport.Failure("未能读取固件版本")}
            return result
        }.value
        firmwareProfile = profile
        UserDefaults.standard.set(profile.rawValue,forKey:profileKey)
        name = url.lastPathComponent
        UserDefaults.standard.set(name,forKey:key)
        if engine == nil { try await startEngine() }
        else { reboot(reload:true) }
    }
    private func startEngine() async throws {
        let font = try await Task.detached(priority:.userInitiated) {
            try PreviewFont.prepare()
        }.value
        #if targetEnvironment(simulator)
        let log:URL? = base.appendingPathComponent("ap.log")
        #else
        let log:URL? = nil
        #endif
        let vm=try Engine(image:image,font:font,log:log)
        vm.configureDisplay(firmwareProfile, fastStart: fastStart)
        engine=vm
        vm.launch()
    }
    func reboot(reload:Bool=false) {
        guard let engine, tft_ready() != 0 else {return}
        off=false;mode="";hold=false
        advancingCharge = false
        if reload {
            chargeMode = .unplugged
            publishCharge()
        }
        engine.configureDisplay(firmwareProfile, fastStart: fastStart)
        engine.restart(reload:reload, chargeOnly:chargeMode == .parked)
        revision += 1
        state = engine.bus.snapshot
    }
    func power() {
        if off {reboot()}
        else if plugged { setChargeMode(chargeMode == .parked ? .running : .parked) }
        else if usable { bus?.powerOff(); off=true; mode="" }
    }
    private func publishCharge() {
        bus?.charging(active:plugged, soc:batteryPercent, minutes:chargeMinutes, full:batteryPercent == 100)
    }
    func setChargeMode(_ target: ChargeMode) {
        guard canCharge, target != chargeMode else { return }
        let wasParked = chargeMode == .parked
        advancingCharge = false
        chargeMode = target
        mode = ""
        hold = false
        publishCharge()
        // Only a change in the power-on reason needs a guest reset.
        if wasParked && !plugged {
            bus?.powerOff()
            off = true
        } else if wasParked || target == .parked || off {
            reboot()
        }
    }
    func setBattery(_ percent: Int, minutes: Int? = nil, connect: Bool = false) {
        advancingCharge = false
        batteryPercent = min(100, max(0, percent))
        input.soc = String(batteryPercent)
        if let minutes { chargeMinutes = min(1440, max(0, minutes)) }
        if connect && !plugged {
            setChargeMode(off ? .parked : .running)
        } else {
            publishCharge()
        }
    }
    func toggleProgress() {
        guard plugged, usable, batteryPercent < 100 else { return }
        advancingCharge.toggle()
        nextChargeStep = ProcessInfo.processInfo.systemUptime + 1
    }
    private func advanceCharge() {
        let now = ProcessInfo.processInfo.systemUptime
        guard advancingCharge, usable, now >= nextChargeStep else { return }
        nextChargeStep = now + 1
        let remaining = 100 - batteryPercent
        guard remaining > 0 else { advancingCharge = false; return }
        chargeMinutes -= (chargeMinutes + remaining / 2) / remaining
        batteryPercent += 1
        input.soc = String(batteryPercent)
        if batteryPercent == 100 { advancingCharge = false }
        publishCharge()
    }
    func pulse() {
        guard let s=bus?.snapshot else{return}
        if s.powered != state.powered || s.connected != state.connected || s.error != state.error ||
            s.tireError != state.tireError || s.tiresReady != state.tiresReady ||
            s.speed != state.speed || s.watts != state.watts || s.driving != state.driving ||
            s.brake != state.brake || s.throttle != state.throttle || s.trip != state.trip ||
            s.nitroLevel != state.nitroLevel || s.nitroActive != state.nitroActive ||
            s.canReleaseNitro != state.canReleaseNitro {state=s}
        if advancingCharge { advanceCharge() }
    }
    func selectGear(_ value:String) {
        if !mode.isEmpty { choose("") }
        gear=value;bus?.gear(value)
    }
    func choose(_ m:String) {mode=m;bus?.mode(m)}
    func keyPress(_ word:Int) {bus?.button(word,hold:hold)}
    func apply() {
        let e=input
        func decimal(_ s:String)->Double?{Double(s.replacingOccurrences(of:",",with:"."))}
        guard let soc=Int(e.soc), (0...100).contains(soc),let range=decimal(e.range),(0...999).contains(range),
              let km=decimal(e.odo),(0...999999).contains(km),let temp=Int(e.temp),(-50...100).contains(temp),
              let f=decimal(e.front),let r=decimal(e.rear),(0...9.9).contains(f),(0...9.9).contains(r),
              let ft=Int(e.fTemp),let rt=Int(e.rTemp),(-40...125).contains(ft),(-40...125).contains(rt)
        else {error="请检查数值。电量为 0–100%，胎压为 0–9.9 bar，胎温为 −40–125 ℃。";return}
        if soc != batteryPercent { setBattery(soc) }
        bus?.readings(soc:soc,range:range,odometer:km)
        bus?.temperature(temp)
        bus?.tires(front:f,frontTemp:ft,rear:r,rearTemp:rt)
        bus?.tireBinding(front:e.frontLinked,rear:e.rearLinked)
    }
}

struct Meter: UIViewRepresentable {
    func makeUIView(context:Context)->Screen { Screen() }
    func updateUIView(_ uiView:Screen,context:Context){}
    static func dismantleUIView(_ uiView:Screen,coordinator:()) {uiView.stop()}
}

final class Screen:UIView {
    private var refresh: CADisplayLink?
    private var previous: UInt64 = 0
    private static let space = CGColorSpaceCreateDeviceRGB()
    // Retain a writable destination across empty polls. The provider owns each
    // completed buffer until Core Animation is finished displaying it.
    private final class Reader {
        private var next: UnsafeMutablePointer<UInt32>?
        deinit { next?.deallocate() }
        @MainActor func image(after previous:UInt64, at tick:Double) -> (UInt64,CGImage)? {
            let count=854*480
            let buffer = next ?? .allocate(capacity:count)
            next=buffer
            let stamp=tft_display_frame(buffer,previous,tick)
            guard stamp != 0, stamp != previous else{return nil}
            guard let provider=CGDataProvider(dataInfo:nil,data:buffer,size:count*4,releaseData:{_,raw,_ in
                UnsafeMutableRawPointer(mutating:raw).assumingMemoryBound(to:UInt32.self).deallocate()
            }) else {return nil}
            next=nil
            let info=CGBitmapInfo.byteOrder32Little.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue))
            guard let cg=CGImage(width:854,height:480,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:3416,space:Screen.space,bitmapInfo:info,provider:provider,decode:nil,shouldInterpolate:true,intent:.defaultIntent) else{return nil}
            return (stamp,cg)
        }
    }
    private let reader=Reader()
    override func didMoveToWindow() {
        super.didMoveToWindow()
        stop()
        backgroundColor = .black
        layer.contentsGravity = .resizeAspect
        if window != nil {
            let l = CADisplayLink(target:self,selector:#selector(updateMeter))
            l.preferredFrameRateRange = CAFrameRateRange(minimum:30,maximum:60,preferred:60)
            l.add(to:.main,forMode:.common); refresh=l
        }
    }
    func stop(){refresh?.invalidate();refresh=nil}
    @objc private func updateMeter(){
        guard let (stamp,cg)=reader.image(after:previous,at:refresh?.targetTimestamp ?? 0) else{return}
        previous=stamp
        CATransaction.begin();CATransaction.setDisableActions(true)
        layer.contents=cg
        CATransaction.commit()
    }
    static func screenshot()->UIImage?{
        guard let (_,cg)=Reader().image(after:0,at:0) else{return nil}
        return UIImage(cgImage:cg)
    }
}
