// SPDX-License-Identifier: BSD-3-Clause
import SwiftUI
import Charts
import UniformTypeIdentifiers

extension Color {
    static let ink = Color(red:0.025,green:0.058,blue:0.105)
    static let pane = Color(red:0.055,green:0.107,blue:0.168)
    static let aqua = Color(red:0.26,green:0.86,blue:0.94)
    static let mintSignal = Color(red:0.46,green:0.93,blue:0.72)
    static let amber = Color(red:1,green:0.73,blue:0.35)
    static let lavender = Color(red:0.69,green:0.62,blue:1)
    static let quiet = Color(red:0.62,green:0.71,blue:0.80)
}
extension View {
    func panel(_ tint:Color = .pane) -> some View {
        self.padding(16).frame(maxWidth:.infinity,alignment:.leading)
            .background(RoundedRectangle(cornerRadius:20,style:.continuous)
                .fill(LinearGradient(colors:[tint,Color.pane.opacity(0.65)],startPoint:.topLeading,endPoint:.bottomTrailing)))
            .overlay(RoundedRectangle(cornerRadius:20).stroke(Color.white.opacity(0.085),lineWidth:1))
    }
    func eyebrow() -> some View {
        font(.caption2.weight(.bold)).tracking(1.3).foregroundStyle(Color.quiet)
    }
}

enum Page: String, CaseIterable, Identifiable {
    case clocks = "Clocks", sky = "GNSS", lab = "Servo lab", logs = "Logbook", settings = "Connect"
    var id: String { rawValue }
    var icon:String {
        switch self {
        case .clocks: "waveform.path.ecg"
        case .sky: "antenna.radiowaves.left.and.right"
        case .lab: "slider.horizontal.3"
        case .logs: "tray.full.fill"
        case .settings: "point.3.connected.trianglepath.dotted"
        }
    }
}

@main struct TimeCardStudio: App {
    @State private var model = Monitor()
    var body: some Scene {
        WindowGroup { StudioView().environment(model).preferredColorScheme(.dark).tint(.aqua) }
    }
}

private enum Instrument: String, CaseIterable {
    case timing = "Timing", motion = "3D & IMU", atomic = "Atomic", sensors = "Sensors"
}

struct StudioView: View {
    @Environment(Monitor.self) private var model
    @Environment(\.horizontalSizeClass) private var size
    @Environment(\.scenePhase) private var scene
    @State private var page: Page = .clocks
    @State private var pairing = false
    @State private var message: String?
    @State private var showingAlarms = false
    @State private var window = 60
    @State private var instrument: Instrument = .timing
    @State private var oscillator: Oscillator = .sa53
    private var clocksAvailable: [Oscillator] {
        model.connected ? model.snapshot.oscillators(for: model.device) : Oscillator.allCases
    }
    private var selectedClock: Oscillator? {
        clocksAvailable.contains(oscillator) ? oscillator : clocksAvailable.first
    }
    private var showMotion: Bool { instrument == .motion }
    private var request: CardViewRequest {
        guard !pairing && !showingAlarms else { return .standard }
        if page == .sky { return .sky }
        if page == .clocks && instrument == .atomic && selectedClock == .mro50 && model.snapshot.artAvailable { return .mro50 }
        if page == .clocks && instrument == .sensors { return .sensors }
        return .standard
    }
    var body: some View {
        @Bindable var model=model
        Group {
            if size == .regular {
                NavigationSplitView {
                    List {
                        Section("Workspace") {
                            ForEach(Page.allCases) { p in
                                Button { page=p } label: {
                                    Label(p.rawValue,systemImage:p.icon).foregroundStyle(page == p ? Color.aqua : Color.white)
                                }.listRowBackground(page == p ? Color.aqua.opacity(0.14) : Color.clear)
                            }
                        }
                        Section("Hardware") {
                            ForEach(model.snapshot.clocks) { c in
                                Button { model.selection=c.id; page = .clocks } label: {
                                    VStack(alignment:.leading,spacing:5) {
                                        Text(c.name).font(.headline).foregroundStyle(.white)
                                        Text(model.reading(c)).monospacedDigit().foregroundStyle(Color.aqua)
                                    }
                                }
                            }
                        }
                    }.navigationTitle("Time Card Studio").navigationBarTitleDisplayMode(.inline)
                } detail: { NavigationStack { screen(page) } }
            } else {
                TabView(selection:$page) {
                    ForEach(Page.allCases) { p in
                        NavigationStack { screen(p) }.tabItem { Label(p.rawValue,systemImage:p.icon) }.tag(p)
                    }
                }
            }
        }
        .task(id:"\(model.revision)-\(model.paused)-\(scene == .active)-\(request.rawValue)-\(model.interval)") {
            if scene == .active && !model.paused { await model.stream(view:request) }
            else { model.cancelAtomic() }
        }
        .onChange(of: page) { _, _ in model.cancelAtomic() }
        .onChange(of: instrument) { _, _ in model.cancelAtomic() }
        .onChange(of: oscillator) { _, _ in model.cancelAtomic() }
        .onChange(of: model.revision) { _, _ in oscillator = .sa53 }
        .sheet(isPresented:$pairing) { PairView() }
        .sheet(isPresented:$showingAlarms) { AlarmView() }
        .alert("Time Card Studio",isPresented:Binding(get:{message != nil || model.issue != nil},set:{if !$0 { message=nil;model.issue=nil }})) {
            Button("OK") { message=nil;model.issue=nil }
        } message: { Text(message ?? model.issue ?? "") }
        #if DEBUG && targetEnvironment(simulator)
        .onAppear {
            if let p = Page.allCases.first(where:{ProcessInfo.processInfo.arguments.contains("-"+$0.rawValue)}) { page=p }
            if ProcessInfo.processInfo.arguments.contains("-IMU") { instrument = .motion }
            if ProcessInfo.processInfo.arguments.contains("-SA53") { instrument = .atomic }
            if ProcessInfo.processInfo.arguments.contains("-ART") { instrument = .atomic; oscillator = .mro50 }
            if ProcessInfo.processInfo.arguments.contains("-Sky") { page = .sky }
            if ProcessInfo.processInfo.arguments.contains("-Sensors") { instrument = .sensors }
        }
        #endif
    }

    private func screen(_ p:Page) -> some View {
        ScrollView {
            VStack(alignment:.leading,spacing:16) {
                HStack {
                    Button { pairing=true } label: {
                        HStack(spacing:7) {
                            Circle().fill(model.status == "Live" && !model.paused ? Color.mintSignal : .amber).frame(width:8,height:8)
                            Text(model.paused ? "Paused" : (p == .clocks && showMotion ? "Clocks: \(model.status)" :
                                model.status == "Live" && model.snapshot.direct ? "Direct" : model.status))
                                .fontWeight(.semibold)
                            if let host=model.address, p != .clocks || !showMotion { Text(host).lineLimit(1) }
                            Image(systemName:"chevron.down").font(.caption2)
                        }.font(.caption).foregroundStyle(Color.white).padding(.horizontal,12).padding(.vertical,8)
                            .background(Color.white.opacity(0.08),in:Capsule())
                    }
                    Spacer()
                    if let receipt=model.receipt, model.connected {
                        Text(receipt,style:.time).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Button { showingAlarms=true } label: {
                        Image(systemName:model.alarms.isEmpty ? "bell" : "bell.badge.fill")
                            .foregroundStyle(model.alarms.isEmpty ? Color.quiet : .amber)
                    }.accessibilityLabel("Session alarms").frame(width:36,height:36)
                    if p == .clocks || p == .sky {
                        Button { model.paused.toggle() } label: {
                            Image(systemName:model.paused ? "play.fill" : "pause.fill").frame(width:34,height:34)
                        }.accessibilityLabel(model.paused ? "Resume" : "Pause")
                    }
                }
                if let warning=model.warning {
                    Label(warning,systemImage:"exclamationmark.triangle").font(.callout).foregroundStyle(Color.amber)
                }
                switch p {
                case .clocks:
                    Picker("Clock view", selection: $instrument) {
                        ForEach(Instrument.allCases, id: \.self) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }.pickerStyle(.segmented)
                    switch instrument {
                    case .motion:
                        MotionDashboard(active: page == .clocks && scene == .active && !pairing && !showingAlarms)
                            .id(model.revision)
                    case .atomic:
                        if clocksAvailable.count > 1 {
                            Picker("Atomic clock", selection: $oscillator) {
                                ForEach(clocksAvailable, id: \.self) { clock in
                                    Text(clock == .sa53 ? "MAC · SA53" : "ART · mRO-50").tag(clock)
                                }
                            }.pickerStyle(.segmented)
                        }
                        if let selectedClock {
                            AtomicDashboard(clock: selectedClock).id(selectedClock)
                        } else {
                            ContentUnavailableView("Atomic clock unavailable", systemImage: "atom",
                                description: Text("Connect to a supported Windows Time Card or try both clocks in Demo."))
                        }
                    case .sensors: SensorDashboard()
                    case .timing: clocks
                    }
                case .sky: SkyView().id(model.revision)
                case .lab: ServoLab()
                case .logs: Logbook()
                case .settings: Connections(pairing:$pairing, active: page == .settings && scene == .active && !pairing && !showingAlarms) {
                    instrument = .motion
                    page = .clocks
                }
                }
            }.frame(maxWidth:1150).padding(.horizontal,16).padding(.bottom,24).frame(maxWidth:.infinity)
        }
        .background(Color.ink.ignoresSafeArea())
        .navigationTitle(p == .clocks ? "Time Card Studio" : p == .sky ? "GNSS & Sky Map" : p.rawValue)
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private var clocks: some View {
        if let card = model.device {
            let points = Array(model.points.suffix(window))
            VStack(alignment:.leading,spacing:12) {
                HStack {
                    Text("PHASE OFFSET").eyebrow()
                    Spacer()
                    Menu {
                        ForEach(model.snapshot.clocks) { item in
                            Button(item.name) { model.selection=item.id }
                        }
                    } label: {
                        HStack(spacing:5) { Text(card.name).lineLimit(1);Image(systemName:"chevron.down") }.font(.subheadline.bold())
                    }
                }
                Text(model.reading(card)).font(.system(size:41,weight:.medium,design:.rounded))
                    .lineLimit(1).minimumScaleFactor(0.54).monospacedDigit().foregroundStyle(.white).contentTransition(.numericText())
                HStack {
                    Text(!card.epochPlausible ? "PHC predates 2000. Phase withheld." : model.bias == 0 ? "PHC minus host clock" : "PHC minus \(model.bias) s minus host")
                    Spacer()
                    LockBadge(value:card.locked)
                }.font(.caption).foregroundStyle(Color.quiet)
                Trace(points:points, color:.aqua).frame(height:size == .regular ? 220 : 150)
                HStack {
                    ForEach([30,60,300],id:\.self) { n in
                        Button("\(n)") { window=n }.font(.caption.weight(.bold))
                            .padding(.horizontal,11).padding(.vertical,6)
                            .foregroundStyle(window == n ? Color.ink : Color.quiet)
                            .background(window == n ? Color.aqua : Color.clear,in:Capsule())
                    }
                    Spacer()
                    Text("\(points.count) samples").font(.caption2).foregroundStyle(Color.quiet)
                }
            }.panel(Color(red:0.05,green:0.19,blue:0.25))
            Metrics(points:points)
            HStack {
                Text("Hardware").font(.title3.bold())
                Spacer()
                Button {
                    do {
                        try model.save(name:(model.connected ? "" : "Demo · ")+card.name+" · bias \(model.bias) s", points:model.points)
                        message="Saved \(model.points.count) samples to Logbook."
                    } catch { message=error.localizedDescription }
                } label: { Label("Save trace",systemImage:"tray.and.arrow.down") }.font(.subheadline.weight(.medium))
                    .disabled(model.points.count<2)
            }
        } else {
            ContentUnavailableView("No selected clock",systemImage:"waveform.path.ecg",description:Text("Choose an available clock or check the gateway."))
        }
        LazyVGrid(columns:[GridItem(.adaptive(minimum:290),spacing:12)],spacing:12) {
            ForEach(model.snapshot.clocks) { card in
                Button { model.selection=card.id } label: {
                    HStack(spacing:11) {
                        Image(systemName:card.source.contains("Linux") || card.name.contains("Port") ? "network" : "cpu")
                            .foregroundStyle(Color.aqua).frame(width:36,height:36)
                            .background(Color.aqua.opacity(0.10),in:RoundedRectangle(cornerRadius:11))
                        VStack(alignment:.leading,spacing:4) {
                            Text(card.name).font(.subheadline.bold()).lineLimit(1)
                            Text(card.source).font(.caption).foregroundStyle(Color.quiet)
                        }
                        Spacer(minLength:0)
                        Text(model.reading(card)).font(.system(.subheadline,design:.monospaced)).lineLimit(1).minimumScaleFactor(0.6)
                    }.panel().overlay(RoundedRectangle(cornerRadius:20).stroke(card.id == model.selection ? Color.aqua.opacity(0.7) : .clear))
                }.buttonStyle(.plain)
            }
        }
        if let c=model.device { HardwareDetails(card:c) }
    }
}

struct LockBadge:View {
    var value:Bool?
    var body:some View {
        Text(value == true ? "Locked" : value == false ? "Unlocked" : "Lock unknown")
            .font(.caption.bold()).foregroundStyle(value == true ? Color.mintSignal : value == false ? .amber : .quiet)
    }
}

struct Trace:View {
    var points:[Point]
    var color:Color
    @State private var selection:Double?
    var body:some View {
        let base = points.first?.time ?? 0
        let values = points.map(\.ns)
        let low=values.min() ?? 0, high=values.max() ?? 1
        let half = max(1, (high-low)*0.65)
        let mid = low+(high-low)/2
        let bottom = mid-half
        if points.count < 2 {
            Text("Collecting samples…").font(.callout).foregroundStyle(Color.quiet).frame(maxWidth:.infinity,maxHeight:.infinity)
        } else {
            Chart {
                ForEach(points) { p in
                    AreaMark(x:.value("Elapsed",p.time-base), yStart:.value("Minimum",bottom),yEnd:.value("Phase",p.ns))
                        .foregroundStyle(LinearGradient(colors:[color.opacity(0.24),.clear],startPoint:.top,endPoint:.bottom))
                    LineMark(x:.value("Elapsed",p.time-base),y:.value("Phase",p.ns)).foregroundStyle(color).lineStyle(.init(lineWidth:2))
                }
                if let selection,let p=points.min(by:{abs($0.time-base-selection)<abs($1.time-base-selection)}) {
                    RuleMark(x:.value("Cursor",p.time-base)).foregroundStyle(.white.opacity(0.6))
                        .annotation(position:.top,overflowResolution:.init(x:.fit(to:.chart),y:.disabled)) {
                            Text(duration(p.ns)).font(.caption.monospacedDigit()).padding(6).background(Color.ink,in:Capsule())
                        }
                }
            }
            .chartYScale(domain:bottom...(mid+half))
            .chartYAxis {
                AxisMarks(position:.leading,values:.automatic(desiredCount:4)) { v in
                    AxisGridLine(stroke:.init(lineWidth:0.5,dash:[3,3])).foregroundStyle(Color.white.opacity(0.25))
                    AxisValueLabel { if let y=v.as(Double.self) { Text(duration(y)).font(.system(size:9,design:.monospaced)) } }
                }
            }
            .chartXAxis {
                AxisMarks(values:.automatic(desiredCount:4)) { v in
                    AxisValueLabel { if let x=v.as(Double.self) { Text("\(x, specifier:"%.1f")s").font(.caption2) } }
                }
            }.chartXSelection(value:$selection)
        }
    }
}

struct Metrics:View {
    let points:[Point]
    var body:some View {
        let s=Statistics(points)
        let fields=[("MEDIAN",duration(s.median)),("ABS. P95",duration(s.p95)),("DRIFT",String(format:"%.2f ppb",s.slope))]
        HStack(spacing:0) {
            ForEach(fields.indices,id:\.self) { i in
                if i>0 { Divider().frame(height:35) }
                VStack(spacing:6) {
                    Text(fields[i].0).eyebrow()
                    Text(points.count<2 ? "N/A" : fields[i].1).font(.subheadline.monospacedDigit().bold()).lineLimit(1).minimumScaleFactor(0.55)
                }.frame(maxWidth:.infinity)
            }
        }.panel()
    }
}
