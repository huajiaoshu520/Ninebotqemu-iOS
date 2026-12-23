import Combine
import SwiftUI
import UniformTypeIdentifiers

private let ember=Color(red:1, green:0.39, blue:0.18)
private let live=Color(red:0.41, green:0.92, blue:0.70)
private let ink=Color(red:0.052,green:0.056,blue:0.068)
private let well=Color(red:0.093,green:0.10,blue:0.119)
private let cap=Color(red:0.16,green:0.171,blue:0.2)
private let quiet=Color(red:0.66,green:0.685,blue:0.73)

private struct Key:ButtonStyle {
    var accent=false
    var height:CGFloat=43
    func makeBody(configuration c:Configuration)->some View {
        c.label.font(.system(size:15,weight:.semibold)).lineLimit(1).minimumScaleFactor(0.7)
            .frame(maxWidth:.infinity,minHeight:height)
            .foregroundStyle(accent ? Color.black : Color.white)
            .background(accent ? ember : cap,in:RoundedRectangle(cornerRadius:12,style:.continuous))
            .overlay(RoundedRectangle(cornerRadius:12).stroke(.white.opacity(0.065),lineWidth:1))
            .scaleEffect(c.isPressed ? 0.96:1).opacity(c.isPressed ? 0.7:1)
    }
}
private extension View {
    func panelBox()->some View {padding(14).background(well,in:RoundedRectangle(cornerRadius:19,style:.continuous))}
    func fullTap()->some View {self.frame(minWidth:40,minHeight:40).contentShape(Rectangle())}
}
private struct Share: UIViewControllerRepresentable {
    let image:UIImage
    func makeUIViewController(context:Context)->UIActivityViewController {
        UIActivityViewController(activityItems:[image],applicationActivities:nil)
    }
    func updateUIViewController(_ controller:UIActivityViewController,context:Context){}
}
private struct Capture:Identifiable { let id=UUID();let image:UIImage }

struct Console: View {
    @ObservedObject var store:Panel
    @Environment(\.scenePhase) private var phase
    @State private var tab=0
    @State private var picking=false
    @State private var localBins=[URL]()
    @State private var chooseLocal=false
    private func selectFirmware() {
        let files = (try? FileManager.default.contentsOfDirectory(at:.documentsDirectory,
            includingPropertiesForKeys:[.isRegularFileKey],options:.skipsHiddenFiles)) ?? []
        localBins = files.filter { file in
            ["bin","img"].contains(file.pathExtension.lowercased()) &&
                (try? file.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile)==true
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        if localBins.isEmpty {picking=true} else {chooseLocal=true}
    }
    @State private var capture:Capture?
    @State private var about=false
    @State private var fullscreen=false
    private let clock=Timer.publish(every:0.05,on:.main,in:.common).autoconnect()
    private var status:String {
        if store.loading{return "校验中"}
        if !store.hasFirmware{return "待导入"}
        if store.off{return "已下电"}
        if store.state.error != nil{return "已断开"}
        if store.usable && store.plugged {return store.chargeMode == .parked ? "关机充电" : "开机充电"}
        if store.usable{return "本机运行"}
        return "启动中"
    }
    private var header:some View {
        HStack(spacing:9) {
            Image(systemName:"gauge.with.dots.needle.67percent").font(.system(size:23,weight:.bold)).foregroundStyle(ember)
            Text("TFT LAB").font(.system(size:22,weight:.black,design:.rounded)).italic()
            Spacer()
            HStack(spacing:6) {
                Circle().fill(store.usable ? live:ember).frame(width:7,height:7)
                Text(status).font(.system(size:12,weight:.medium)).foregroundStyle(quiet)
            }
            Menu {
                if store.hasFirmware {
                    Button {store.power()} label:{Label(store.off || store.chargeMode == .parked ? "上电":"下电",systemImage:"power")}.disabled(!store.canCharge)
                    Button {store.reboot()} label:{Label("重新启动",systemImage:"arrow.clockwise")}.disabled(store.loading || tft_ready()==0)
                    Button {snap()} label:{Label("分享仪表截图",systemImage:"camera")}
                }
                Button {about=true} label:{Label("关于与开源许可",systemImage:"info.circle")}
            } label:{Image(systemName:"ellipsis").font(.body.bold()).foregroundStyle(.white).fullTap().background(well,in:Circle())}
            .accessibilityLabel("更多操作")
        }
    }
    private func welcome(compact: Bool) -> some View {
        VStack(spacing:compact ? 14 : 24) {
            ZStack {
                Circle().fill(RadialGradient(colors:[ember.opacity(0.15),.clear],center:.center,startRadius:0,endRadius:compact ? 40:86))
                ForEach(0..<29,id:\.self) { i in
                    Capsule()
                        .fill(i<20 ? ember : Color.white.opacity(0.16))
                        .frame(width: i%4==0 ? 3 : 2,height:i%4==0 ? 13:6)
                        .offset(y:compact ? -34:-65)
                        .rotationEffect(.degrees(Double(i-14)*9))
                }
                Image(systemName:"doc.badge.plus").font(.system(size:compact ? 24:46,weight:.medium))
            }.frame(width:compact ? 84:158,height:compact ? 84:158)
                .accessibilityHidden(true)
            VStack(spacing:10){
                Text("载入仪表固件").font(.title2.bold())
                Text("从「文件」选择自己的 TFT 固件。\n预览在本机运行，无需连接车辆。")
                    .font(.subheadline).foregroundStyle(quiet).lineSpacing(3)
            }
            if store.loading {
                ProgressView("正在载入").tint(ember)
            } else {
                Button {selectFirmware()} label: {
                    Label("导入 BIN",systemImage:"square.and.arrow.down")
                }.buttonStyle(Key(accent:true,height:52)).frame(maxWidth:302)
                    .accessibilityIdentifier("importBin")
            }
            Text("BES2003  ·  BIN / IMG  ·  最大 16 MiB")
                .font(.system(size:12,design:.monospaced)).foregroundStyle(quiet)
        }.multilineTextAlignment(.center).foregroundStyle(.white)
            .padding(.horizontal,22).padding(.vertical,compact ? 12:28)
    }
    private func snap(){
        if let image=Screen.screenshot(){capture=Capture(image:image)}
    }
    private var screen:some View {
        ZStack {
            Color.black
            Meter().id(store.revision)
            if store.off {
                Color.black
                HStack(spacing:12) {
                    Button {store.power()} label:{Label("上电",systemImage:"power").padding(12).background(ember,in:Capsule()).foregroundStyle(.black)}
                    Button {tab=3;store.setChargeMode(.parked)} label:{Label("关机充电",systemImage:"bolt.fill").padding(12).background(cap,in:Capsule()).foregroundStyle(.white)}
                }.font(.headline).disabled(!store.canCharge)
            } else if store.loading || !store.state.connected {
                Color.black.opacity(0.76)
                VStack(spacing:12){
                    ProgressView().tint(ember)
                    Text(store.loading ? "正在校验固件" : store.state.error ?? "正在启动仪表").font(.subheadline).foregroundStyle(.white)
                }
            }
        }.aspectRatio(854/480.0,contentMode:.fit)
        .clipShape(RoundedRectangle(cornerRadius:fullscreen ? 0:12,style:.continuous))
        .overlay(RoundedRectangle(cornerRadius:fullscreen ? 0:12).stroke(.white.opacity(0.11),lineWidth:0.75))
        .contentShape(Rectangle()).onTapGesture {fullscreen.toggle()}
        .accessibilityLabel("仪表画面，轻点切换全屏")
    }
    private var firmware:some View{
        HStack(spacing:10) {
            VStack(alignment:.leading,spacing:4) {
                Text(store.name).font(.system(size:15,weight:.semibold)).lineLimit(1).truncationMode(.middle)
                Text("BES2003  /  TFT \(store.firmwareProfile.label)").lineLimit(1).minimumScaleFactor(0.78).font(.system(size:11,weight:.medium,design:.monospaced)).foregroundStyle(quiet)
            }.frame(maxWidth:.infinity,alignment:.leading)
            Button {selectFirmware()} label:{
                Label("导入 BIN",systemImage:"square.and.arrow.down").font(.system(size:14,weight:.bold))
                    .padding(.horizontal,13).frame(height:42).background(ember,in:RoundedRectangle(cornerRadius:12)).foregroundStyle(.black)
            }.disabled(store.loading).accessibilityIdentifier("importBin")
        }.padding(.horizontal,3)
    }
    private var tabs: some View {
        HStack(spacing:3) {
            ForEach(0..<4,id:\.self){i in
                let title=["手把","骑行","数据","充电"][i]
                Button {tab=i} label:{
                    HStack(spacing:6) {
                        Image(systemName:["dpad","speedometer","slider.horizontal.3","bolt.fill"][i]).font(.system(size:14))
                        Text(title).font(.system(size:14,weight:.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                    }.frame(maxWidth:.infinity).frame(height:36)
                        .foregroundStyle(tab==i ? .white:quiet)
                        .background(tab==i ? cap:.clear,in:RoundedRectangle(cornerRadius:10))
                }.accessibilityIdentifier("tab"+String(i))
            }
        }.padding(4).background(well,in:RoundedRectangle(cornerRadius:13))
    }
    private var bootControls:some View {
        HStack(spacing:14) {
            Toggle(isOn:$store.fastStart) {
                VStack(alignment:.leading,spacing:3) {
                    Text("凌波微步").font(.subheadline.bold())
                    Text(store.fastStart ? "下次开机跳过动画" : "下次开机播放动画")
                        .font(.caption).foregroundStyle(quiet)
                }
            }
            .accessibilityIdentifier("fastStart262")
            .disabled(store.loading)
            Button(store.off ? "上电预览" : "重启预览") { store.reboot() }
                .buttonStyle(Key(height:40)).frame(width:88)
                .accessibilityIdentifier("previewBoot262")
                .disabled(store.plugged || !store.canCharge)
        }
        .panelBox()
        .padding(.bottom,4)
    }
    private var controls:some View {
        VStack(spacing:12) {
            tabs
            ScrollView(showsIndicators:false) {
                if tab == 0 && store.firmwareProfile.uses262Layout {
                    bootControls
                }
                VStack(spacing:12) {
                    switch tab{
                    case 0...1 where store.plugged:
                        Button("前往充电控制，拔线后恢复骑行"){tab=3}.buttonStyle(Key())
                    case 0: Pad(store:store)
                    case 1: Ride(store:store)
                    case 2: Readings(store:store)
                    default: Charging(store:store)
                    }
                }.disabled(tab == 3 ? !store.canCharge : !store.usable)
                .opacity((tab == 3 ? store.canCharge : store.usable) ? 1:0.55)
                .id(tab)
                .padding(.bottom,16)
            }.scrollDismissesKeyboard(.interactively)
        }
    }
    var body:some View{
        GeometryReader { geo in
            let wide=geo.size.width>geo.size.height*1.18
            ZStack {
                (fullscreen ? Color.black:ink).ignoresSafeArea()
                if !store.hasFirmware {
                    VStack(spacing:0) {
                        header.padding(.horizontal,18).padding(.top,6)
                        ScrollView {
                            welcome(compact:wide || geo.size.height<640)
                                .frame(maxWidth:.infinity,minHeight:max(0,geo.size.height-72))
                        }.scrollBounceBehavior(.basedOnSize)
                    }
                } else if fullscreen {
                    screen.frame(maxWidth:.infinity,maxHeight:.infinity)
                        .overlay(alignment:.topTrailing){
                            Button {fullscreen=false} label:{Image(systemName:"arrow.down.right.and.arrow.up.left").fullTap().background(.black.opacity(0.66),in:Circle())}.foregroundStyle(.white).padding(8)
                        }
                } else if wide {
                    HStack(spacing:18){
                        VStack(spacing:10){ header;Spacer(minLength:0);screen.layoutPriority(1); Spacer(minLength:0);firmware.fixedSize(horizontal:false,vertical:true) }
                        controls.frame(width:min(380,max(292,geo.size.width*0.39)))
                    }.padding(.horizontal,14).padding(.vertical,8)
                } else {
                    VStack(spacing:geo.size.height>730 ? 16:11){
                        header
                        screen.fixedSize(horizontal:false,vertical:true)
                        firmware
                        controls
                    }.frame(maxWidth:680).padding(.horizontal,16).padding(.top,5)
                }
            }.frame(width:geo.size.width,height:geo.size.height)
        }.tint(ember).statusBarHidden(fullscreen)
        .onReceive(clock){_ in if phase == .active {store.pulse()}}
        .onChange(of:phase,initial:true){_,p in UIApplication.shared.isIdleTimerDisabled=(p == .active && !store.off && store.hasFirmware)}
        .onChange(of:store.off){_,v in UIApplication.shared.isIdleTimerDisabled = phase == .active && store.hasFirmware && !v}
        .onChange(of:store.hasFirmware){_,v in UIApplication.shared.isIdleTimerDisabled = phase == .active && v && !store.off}
        .fileImporter(isPresented:$picking,allowedContentTypes:[.data],allowsMultipleSelection:false){ result in
            switch result{
            case .success(let urls): if let file=urls.first { Task{await store.importFile(file)} }
            case .failure(let e): if (e as NSError).code != NSUserCancelledError {store.error=e.localizedDescription}
            }
        }
        .confirmationDialog("我的 iPhone › Ninebot QEMU",isPresented:$chooseLocal,titleVisibility:.visible) {
            ForEach(localBins,id:\.self) { file in
                Button(file.lastPathComponent) { Task { await store.importFile(file) } }
            }
            Button("浏览其他位置…"){picking=true}
            Button("取消",role:.cancel){}
        }
        .sheet(item:$capture){Share(image:$0.image)}
        .sheet(isPresented:$about){ About() }
        .alert("无法载入",isPresented:Binding(get:{store.error != nil},set:{if !$0 {store.error=nil}})){
            Button("知道了"){store.error=nil}
        } message:{Text(store.error ?? "")}

    }
}

private struct Pad:View {
    @ObservedObject var store:Panel
    private func direction(_ code:Int,_ name:String, _ label:String)->some View{
        Button {store.keyPress(code)} label:{Image(systemName:name).font(.system(size:20,weight:.semibold))}
             .buttonStyle(Key(height:48)).accessibilityLabel(label)
    }
    var body:some View{
        VStack(spacing:14) {
            HStack(spacing:12){
                VStack(spacing:8) {
                    HStack(spacing:8) {Color.clear;direction(1,"chevron.up","向上");Color.clear}.frame(height:48)
                    HStack(spacing:8){
                        direction(5,"chevron.left","向左")
                        Button("OK"){store.keyPress(3)}.buttonStyle(Key(accent:true,height:48))
                        direction(6,"chevron.right","向右")
                    }
                    HStack(spacing:8){Color.clear;direction(2,"chevron.down","向下");Color.clear}.frame(height:48)
                }
                Divider().frame(height:151).overlay(.white.opacity(0.06))
                VStack(spacing:8){
                    Button {store.keyPress(64)} label:{Label("媒体",systemImage:"music.note")}
                    Button {store.keyPress(1024)} label:{Label("自定义",systemImage:"star")}
                    Button {store.hold.toggle()} label:{
                        HStack(spacing:5){Image(systemName: store.hold ? "checkmark.circle.fill":"circle").foregroundStyle(store.hold ? ember:quiet);Text("长按")}
                    }
                }.buttonStyle(Key(height:48)).frame(width:98)
            }
        }.panelBox()
        GearBar(store:store)
        Text("上下切换菜单，左右调整选项，媒体键返回。").font(.footnote).foregroundStyle(quiet).frame(maxWidth:.infinity,alignment:.leading)
    }
}
private struct GearBar:View {
    @ObservedObject var store:Panel
    var body:some View {
        VStack(spacing:12) {
            HStack(spacing:7) {
                ForEach(["","P","R","H"],id:\.self){v in
                    Button(v.isEmpty ? "骑行":v){store.choose(v)}.buttonStyle(Key(accent:store.mode==v,height:39))
                        .accessibilityValue(store.mode == v ? "已选" : "未选")
                }
            }
            HStack(spacing:5){
                ForEach(["E","A","C","D","F","S","X1","X2"],id:\.self){v in
                    Button(v){store.selectGear(v)}.buttonStyle(Key(accent:store.gear==v,height:39))
                        .accessibilityValue(store.gear == v ? "已选" : "未选")
                }
            }
        }.panelBox()
    }
}

private struct Ride:View {
    @ObservedObject var store:Panel
    @State private var draggingSpeed:Double?
    @State private var draggingWatts:Double?
    private var braking: Bool { store.state.brake }
    private var throttle: Double { store.state.throttle }
    var body:some View{
        VStack(spacing:10){
            HStack {
                Text("车速").foregroundStyle(quiet)
                Spacer()
                Text(String(format:"%.1f km/h",draggingSpeed ?? store.state.speed)).monospacedDigit().bold()
            }
            Slider(value:Binding(get:{draggingSpeed ?? store.state.speed},set:{v in
                draggingSpeed=v
                store.bus?.speed(v)
            }),in:0...99,step:1,onEditingChanged:{active in if !active {store.pulse();draggingSpeed=nil}}).accessibilityLabel("车速")
            HStack{
                Text("功率").foregroundStyle(quiet)
                Picker("单位",selection:$store.isKW){Text("W%").tag(false);Text("kW").tag(true)}.pickerStyle(.segmented).frame(width:118)
                    .onChange(of:store.isKW){_,v in store.bus?.powerUnit(v)}
                Spacer()
                Text("\(Int(draggingWatts ?? Double(store.state.watts))) W").monospacedDigit().bold()
            }
            Slider(value:Binding(get:{draggingWatts ?? Double(store.state.watts)},set:{draggingWatts=$0;store.bus?.watts(Int($0))}),in:-3000...5000,step:25,onEditingChanged:{active in if !active {store.pulse();draggingWatts=nil}}).accessibilityLabel("功率")
            HStack(spacing:7){
                Button("回收"){store.bus?.preset(.regen)}
                Button("滑行"){store.bus?.preset(.coast)}
                Button("加速"){store.bus?.preset(.accelerate)}
                Button("停车"){store.bus?.stopDrive()}
            }.buttonStyle(Key(height:41))
        }.panelBox()
        GearBar(store:store)
        VStack(spacing:12) {
            HStack{
                Text("氮气").bold()
                ProgressView(value:Double(store.state.nitroLevel),total:100).tint(.purple)
                Text("\(store.state.nitroLevel)%").monospacedDigit()
            }
            HStack(spacing:7){
                let enabled = store.state.nitroActive || store.state.canReleaseNitro
                Button(store.state.nitroActive ? "停止释放":"释放氮气"){
                    store.bus?.nitro(!store.state.nitroActive)
                }.buttonStyle(Key(accent:enabled)).disabled(!enabled).opacity(enabled ? 1 : 0.5)
                Button("补满"){store.bus?.refillNitro()}.buttonStyle(Key())
                    .disabled(store.plugged).opacity(store.plugged ? 0.5 : 1)
            }
        }.panelBox()
        VStack(spacing:12) {
            HStack { Text("转把"); Spacer(); Text("\(Int(throttle))%").monospacedDigit() }
            // Only a gesture should drive the bus. A preset clearing the throttle
            // must not trigger another drive command on the next UI refresh.
            Slider(value:Binding(get:{throttle},set:{t in
                store.bus?.drive(throttle:t,brake:braking)
            }),in:0...100,step:1).accessibilityLabel("转把")
            HStack(spacing:6){
                Button("松开"){
                    if store.state.driving {store.bus?.drive(throttle:0,brake:braking)}
                }.buttonStyle(Key())
                Button(braking ? "解除刹车":"刹车"){
                    store.bus?.drive(throttle:throttle,brake:!braking)
                }.buttonStyle(Key(accent:braking))
                Button("停止"){store.bus?.stopDrive()}.buttonStyle(Key())
            }
            HStack {
                Text(String(format:"模拟里程  %.2f km",store.state.trip)).monospacedDigit()
                Spacer()
                Button("清零"){store.bus?.resetTrip()}
            }.font(.subheadline)
        }.panelBox()
        .onDisappear {if store.bus?.snapshot.brake == true {store.bus?.stopDrive()}}
    }
}

private struct Charging: View {
    @ObservedObject var store: Panel
    private var minutes:Int { store.chargeMinutes }
    private var full:Bool { store.batteryPercent == 100 }
    private func mode(_ label:String,_ value:Panel.ChargeMode,_ id:String)->some View {
        Button(label) { store.setChargeMode(value) }
            .buttonStyle(Key(accent:store.chargeMode == value))
            .accessibilityIdentifier(id)
    }
    private func preset(_ label:String,_ percent:Int,_ eta:Int)->some View {
        Button(label) { store.setBattery(percent, minutes:eta, connect:true) }
            .buttonStyle(Key(height:41)).accessibilityIdentifier("chargePreset\(percent)")
    }
    private func changeTime(_ delta:Int)->some View {
        Button {
            store.setBattery(store.batteryPercent, minutes:minutes + delta)
        } label: {
            Image(systemName:delta < 0 ? "minus" : "plus").font(.system(size:15,weight:.bold))
                .frame(width:39,height:39).background(cap,in:RoundedRectangle(cornerRadius:11))
        }.foregroundStyle(.white)
        .disabled(delta < 0 ? minutes == 0 : minutes == 1440)
        .accessibilityLabel(delta < 0 ? "减少一分钟" : "增加一分钟")
    }
    var body: some View {
        VStack(spacing:13) {
            HStack(spacing:7) {
                mode(store.plugged ? "拔线" : "未插电",.unplugged,"chargeUnplug")
                mode("开机充电",.running,"chargeHome")
                mode("关机充电",.parked,"chargeParked")
            }
            HStack {
                Label("电量",systemImage:store.plugged ? "battery.100percent.bolt" : "battery.75percent")
                Spacer()
                Text("\(store.batteryPercent)%").font(.title3.bold()).monospacedDigit().foregroundStyle(live)
            }
            Slider(value:Binding(get:{Double(store.batteryPercent)},set:{ store.setBattery(Int($0)) }),
                   in:0...100,step:1).tint(live).accessibilityLabel("充电电量")
            HStack {
                Text("预计还需").foregroundStyle(quiet)
                Spacer()
                Text(full ? "已充满" : minutes == 0 ? "未知" : "\(minutes/60)h \(minutes%60)m").monospacedDigit().bold()
                changeTime(-1)
                changeTime(1)
            }.disabled(full)
            Slider(value:Binding(get:{Double(full ? 0 : minutes)},set:{store.setBattery(store.batteryPercent,minutes:Int($0))}),
                   in:0...1440,step:1).disabled(full).accessibilityLabel("剩余分钟")
            HStack(spacing:7) {
                preset("17% · 4h54m",17,294)
                preset("39% · 5h6m",39,306)
                preset("充满",100,0)
            }
        }.panelBox()
        VStack(spacing:10) {
            Button {
                store.toggleProgress()
            } label: {
                Label(store.advancingCharge ? "暂停演示" : "自动演示，每秒增加 1%",systemImage:store.advancingCharge ? "pause.fill":"play.fill")
            }.buttonStyle(Key(accent:store.advancingCharge))
                .disabled(!store.plugged || full).opacity(store.plugged && !full ? 1:0.5)
                .accessibilityIdentifier("chargePlay")
            Text("点预设可直接插电。切换开机与关机充电会重启模拟仪表。剩余时间调到 0 表示未知，画面由导入的固件决定。")
                .font(.footnote).foregroundStyle(quiet).frame(maxWidth:.infinity,alignment:.leading)
        }.panelBox()
    }
}

private struct Readings:View {
    @ObservedObject var store:Panel
    @State private var updated=false
    @FocusState private var writing:Bool
    private func field(_ title:String,_ v:Binding<String>)->some View{
        VStack(alignment:.leading,spacing:6){
            Text(title).font(.footnote).foregroundStyle(quiet).lineLimit(1).minimumScaleFactor(0.8)
            TextField(title,text:v).font(.system(size:18,weight:.medium,design:.monospaced)).keyboardType(.numbersAndPunctuation)
                .focused($writing).padding(.horizontal,10).frame(height:40).background(ink,in:RoundedRectangle(cornerRadius:10))
                .onChange(of:v.wrappedValue){_,_ in updated=false}
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    var body:some View{
        VStack(spacing:12){
            HStack(spacing:10){field("电量 %",$store.input.soc);field("续航 km",$store.input.range)}
            HStack(spacing:10){field("总里程 km",$store.input.odo);field("气温 °C",$store.input.temp)}
            Divider()
            HStack(spacing:10){field("前胎压 bar",$store.input.front);field("前胎温 °C",$store.input.fTemp)}
            HStack(spacing:10){field("后胎压 bar",$store.input.rear);field("后胎温 °C",$store.input.rTemp)}
            HStack(spacing:15){
                Toggle("前轮绑定",isOn:$store.input.frontLinked).onChange(of:store.input.frontLinked){_,_ in updated=false}
                Toggle("后轮绑定",isOn:$store.input.rearLinked).onChange(of:store.input.rearLinked){_,_ in updated=false}
            }.font(.system(size:14))
            if let text=store.state.tireError {Text(text).font(.footnote).foregroundStyle(.yellow)}
            Button(updated ? "已发送模拟数据":"应用模拟数据"){writing=false;store.apply();updated=store.error==nil}.buttonStyle(Key(accent:true))
        }.panelBox()
        VStack(spacing:16){
            Toggle("模拟蓝牙连接",isOn:$store.ble).onChange(of:store.ble){_,v in store.bus?.ble(v)}
            Button("同步手机时间"){store.bus?.syncClock()}.buttonStyle(Key())
        }.panelBox()
    }
}
private struct About:View {
    @Environment(\.dismiss) private var close
    var body:some View {
        NavigationStack {
            List {
                Section("TFT Lab · \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")") {
                    Text("QEMU 10.1.2 · BES2003 TFT · TCI")
                    Text("固件在手机上解释执行，开机和画面更新会比实车慢。轻点画面可放大。模拟器仅使用本机虚拟数据。")
                }
                Section("导入 BIN"){
                    Text("自备与 BES2003 匹配的 TFT 2.6.2、2.5.17、2.5.15 完整包或兼容 NOR 镜像。请只使用可信来源的固件。")
                    Text("应用只在本机保存当前预览，下次启动会自动载入。导入失败会保留上次预览。")
                }
                NavigationLink("开源许可"){
                    ScrollView {
                        Text(["Licenses.txt","Preview-OFL.txt"].compactMap {
                            try? String(contentsOf:Bundle.main.bundleURL.appendingPathComponent($0),encoding:.utf8)
                        }.joined(separator:"\n\n"))
                            .font(.system(size:11,design:.monospaced)).padding().textSelection(.enabled)
                    }.navigationTitle("开源许可")
                }
            }.navigationTitle("关于 TFT Lab")
            .toolbar{ToolbarItem(placement:.confirmationAction){Button("完成"){close()}}}
        }
    }
}
