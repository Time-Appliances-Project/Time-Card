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
    case clocks = "Clocks", sky = "GNSS", stick = "Time Stick", lab = "Servo lab", logs = "Logbook", settings = "Connect"
    var id: String { rawValue }
    var icon: Image {
        switch self {
        case .clocks: Image(systemName:"waveform.path.ecg")
        case .sky: Image(systemName:"antenna.radiowaves.left.and.right")
        case .stick: Image("TimeStickMark")
        case .lab: Image(systemName:"slider.horizontal.3")
        case .logs: Image(systemName:"tray.full.fill")
        case .settings: Image(systemName:"point.3.connected.trianglepath.dotted")
        }
    }
    var label: some View {
        Label { Text(rawValue) } icon: { icon }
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
    private var request: CardViewRequest {
        guard !pairing && !showingAlarms else { return .standard }
        if page == .sky { return .sky }
        if page == .clocks && instrument == .atomic && model.oscillator == .mro50 { return .mro50 }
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
                                    p.label.foregroundStyle(page == p ? Color.aqua : Color.white)
                                }.listRowBackground(page == p ? Color.aqua.opacity(0.14) : Color.clear)
                            }
                        }
                        Section("Hardware") {
                            ForEach(model.sources) { c in
                                Button { model.selection=c.id; if page != .sky { page = .clocks } } label: {
                                    HStack {
                                        Text(c.name).font(.subheadline.bold()).foregroundStyle(.white)
                                        Spacer()
                                        if model.selection == c.id { Image(systemName:"checkmark").foregroundStyle(Color.aqua) }
                                    }
                                }
                            }
                        }
                    }.navigationTitle("Time Card Studio").navigationBarTitleDisplayMode(.inline)
                } detail: { NavigationStack { screen(page) } }
            } else {
                TabView(selection:$page) {
                    ForEach(Page.allCases.filter { $0 != .lab }) { p in
                        NavigationStack { screen(p) }.tabItem { p.label }.tag(p)
                    }
                }
            }
        }
        .task(id:"\(model.revision)-\(model.selection)-\(model.paused)-\(scene == .active)-\(request.rawValue)-\(model.interval)-\(page == .stick)") {
            if scene == .active && !model.paused && page != .stick { await model.stream(view:request) }
            else { model.cancelAtomic() }
        }
        .onChange(of: page) { _, _ in model.cancelAtomic() }
        .onChange(of: instrument) { _, _ in model.cancelAtomic() }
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
            if ProcessInfo.processInfo.arguments.contains("-ART") && !model.connected {
                instrument = .atomic
                model.selection = "ptp3"
            }
            if ProcessInfo.processInfo.arguments.contains("-Sky") { page = .sky }
            if ProcessInfo.processInfo.arguments.contains("-Sensors") { instrument = .sensors }
        }
        #endif
    }

    @ViewBuilder private func screen(_ p:Page) -> some View {
        if p == .stick {
            if page == .stick { TimeStickWorkspace().toolbar(.hidden, for: .navigationBar) }
        } else {
            cardScreen(p)
        }
    }

    private func cardScreen(_ p:Page) -> some View {
        ScrollView {
            VStack(alignment:.leading,spacing:16) {
                HStack {
                    Button { pairing=true } label: {
                        HStack(spacing:7) {
                            Circle().fill(model.status == "Live" && !model.paused ? Color.mintSignal : .amber).frame(width:8,height:8)
                            Text(model.paused ? "Paused" :
                                model.status == "Live" && model.snapshot.direct ? "Direct" : model.status)
                                .fontWeight(.semibold)
                            if let host=model.address { Text(host).lineLimit(1).minimumScaleFactor(0.75) }
                            Image(systemName:"chevron.down").font(.caption2)
                        }.font(.caption).foregroundStyle(Color.white).padding(.horizontal,12).padding(.vertical,8)
                            .background(Color.white.opacity(0.08),in:Capsule())
                    }
                    Spacer()
                    if let receipt=model.receipt, model.connected, size == .regular {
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
                if p == .clocks || p == .settings || (p == .sky && (model.snapshot.direct || !model.connected)) {
                    CardSelector()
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
                    if model.clockOnly && instrument != .atomic {
                        ClockOnlyNotice()
                    } else {
                        switch instrument {
                        case .motion:
                            MotionDashboard(active: page == .clocks && scene == .active && !pairing && !showingAlarms)
                                .id("\(model.revision)-\(model.selection)")
                        case .atomic:
                            if let selectedClock = model.oscillator {
                                AtomicDashboard(clock: selectedClock).id(model.selection)
                            } else {
                                ContentUnavailableView("Atomic clock unavailable", systemImage: "atom",
                                    description: Text("Select a Time Card with a supported oscillator."))
                            }
                        case .sensors: SensorDashboard().id(model.selection)
                        case .timing: clocks
                        }
                    }
                case .sky:
                    if model.clockOnly { ClockOnlyNotice() }
                    else if !model.connected && model.selection != "card" {
                        ContentUnavailableView("No demo receiver", systemImage:"antenna.radiowaves.left.and.right",
                            description:Text("Choose WiWi Time Card above to explore the sky map."))
                    } else { SkyView().id("\(model.revision)-\(model.selection)") }
                case .lab: ServoLab()
                case .stick: EmptyView()
                case .logs:
                    if size != .regular {
                        NavigationLink { ScrollView { ServoLab().padding() }.navigationTitle(Page.lab.rawValue) } label: {
                            Page.lab.label
                        }
                    }
                    Logbook()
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
                Text("PHASE OFFSET").eyebrow()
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
            ForEach(model.snapshot.direct ? [] : model.snapshot.clocks) { card in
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

private struct CardSelector: View {
    @Environment(Monitor.self) private var model

    private func subtitle(_ source: CardSource) -> String {
        if source.role == .oscillatorOnly { return "mRO-50 · Atomic only" }
        let instrument = source.oscillator?.rawValue ?? "PHC"
        if source.role == .demo { return "\(instrument) · Demo" }
        let id = source.id.hasPrefix("pci-") ? "PCI …\(source.id.suffix(6))" : source.id
        return "\(instrument) · \(id)"
    }

    var body: some View {
        if !model.sources.isEmpty {
            Menu {
                ForEach(model.sources) { source in
                    Button { model.selection = source.id } label: {
                        Label("\(source.name) · \(subtitle(source))",
                              systemImage: model.selection == source.id ? "checkmark" : "cpu")
                    }
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "cpu").font(.title2).foregroundStyle(Color.aqua)
                        .frame(width: 40, height: 40).background(Color.aqua.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.source?.name ?? "Select a card").font(.headline).foregroundStyle(.white)
                        if let selected = model.source {
                            Text(subtitle(selected)).font(.caption.monospacedDigit()).foregroundStyle(Color.quiet)
                        }
                    }
                    Spacer(minLength: 4)
                    if model.sources.count > 1 {
                        Label("Switch", systemImage: "chevron.up.chevron.down")
                            .font(.caption.bold()).foregroundStyle(Color.aqua).fixedSize()
                    }
                }
                .padding(12)
                .background(Color.aqua.opacity(0.065), in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.aqua.opacity(0.25)))
            }.disabled(model.sources.count < 2)
                .accessibilityLabel("Selected card")
                .accessibilityValue(model.source.map { "\($0.name), \(subtitle($0))" } ?? "None")
        }
    }
}

private struct ClockOnlyNotice: View {
    var body: some View {
        ContentUnavailableView("Atomic status only", systemImage: "atom",
            description: Text("This host shares only the ART oscillator. Open Clocks › Atomic, or enable ART instruments on the Windows helper."))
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
