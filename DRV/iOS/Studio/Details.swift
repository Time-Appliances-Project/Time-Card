// SPDX-License-Identifier: BSD-3-Clause
import SwiftUI
import UniformTypeIdentifiers

struct HardwareDetails:View {
    @Environment(Monitor.self) private var model
    let card:DeviceClock
    var body:some View {
        VStack(alignment:.leading,spacing:13) {
            Text("Clock details").font(.headline)
            LabeledContent("Clock",value:card.name)
            if let reference = card.reference { LabeledContent("Reference",value:reference) }
            LabeledContent("Sample window",value:duration(Double(card.width)))
            if let driver=card.driver { LabeledContent("Driver",value:driver) }
            if let inputs=card.inputs { LabeledContent("External timestamps",value:String(inputs)) }
            if let outputs=card.outputs { LabeledContent("Periodic outputs",value:String(outputs)) }
            if !card.pins.isEmpty { LabeledContent("Pins",value:card.pins.joined(separator:", ")) }
            if !card.routes.isEmpty {
                Divider()
                Text("SMA ROUTING").eyebrow()
                ForEach(card.routes) { line in
                    LabeledContent("SMA \(line.id)",value:"\(line.direction.capitalized) · \(line.function)")
                }
            }
            ForEach(card.frequencies) { f in
                LabeledContent("Counter \(f.id)",value:f.hz.map { String(format:"%.3f Hz",$0) } ?? f.state.capitalized)
            }
            Divider()
            Stepper("Card offset   \(model.bias) s",value:Binding(get:{model.bias},set:model.setBias),in:-100...100)
            Text("Subtract a known whole-second difference before comparison. Changing it clears this clock’s history. The gateway compares each PHC to its own host.").font(.caption).foregroundStyle(Color.quiet)
        }.font(.subheadline).panel()
    }
}

// Keep the dot at the reported position. Move only the label in dense clusters.
private struct SkyMarker: Identifiable {
    let satellite: Satellite
    let point: CGPoint
    let label: CGPoint?
    var id: String { satellite.id }

    static func layout(_ satellites: [Satellite], center: CGFloat, radius: CGFloat) -> [Self] {
        var occupied: [CGPoint] = []
        return satellites.sorted { $0.id < $1.id }.map { sat in
            let angle = Double(sat.az) * .pi / 180
            let distance = Double(90 - sat.el) / 90 * radius
            let point = CGPoint(x: center + sin(angle) * distance, y: center - cos(angle) * distance)
            for index in 0...24 {
                let step = index == 0 ? 0.0 : index <= 12 ? 24.0 : 39.0
                let direction = angle + Double(index) * .pi / 6
                let label = CGPoint(x: point.x - step * sin(direction), y: point.y + step * cos(direction))
                guard hypot(label.x - center, label.y - center) <= radius,
                      !occupied.contains(where: { hypot(label.x - $0.x, label.y - $0.y) < 24 }) else { continue }
                occupied.append(label)
                return Self(satellite: sat, point: point, label: label)
            }
            return Self(satellite: sat, point: point, label: nil)
        }
    }
}

struct SkyView:View {
    @Environment(Monitor.self) private var model
    @State private var system = "All"
    @State private var chosen: String?
    @State private var onlyUsed = false
    private let palette = ["GP":Color.aqua,"GA":Color.mintSignal,"GL":Color.amber,"GB":Color.lavender,
                           "SB":Color.pink,"QZ":Color.orange,"IN":Color.yellow,"IM":Color.indigo]
    private let names = ["GP":"GPS","GA":"Galileo","GL":"GLONASS","GB":"BeiDou","GN":"Mixed",
                         "SB":"SBAS","QZ":"QZSS","IN":"NavIC","IM":"IMES"]
    private func key(_ s:Satellite) -> String { String(s.id.prefix(2)) }
    var body:some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let now = Date()
            let ready = !model.paused && (!model.connected || (model.status == "Live" &&
                model.sky.fresh(at: now, interval: model.interval)))
            let receiver = model.snapshot.direct || !model.connected ? model.device : nil
            let source = !model.connected ? "Demo receiver" : model.snapshot.direct ? "GNSS · UART 0" : "Gateway · NMEA receiver"
            VStack(spacing: 14) {
                if !ready { acquisition }
                if !model.sky.satellites.isEmpty { sky(model.sky.satellites, ready: ready) }
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label(source, systemImage: "antenna.radiowaves.left.and.right").font(.subheadline.bold())
                        Spacer()
                        InstrumentTag(title: model.paused ? "PAUSED" : !model.connected ? "DEMO" :
                            ready ? "LIVE" : model.sky.satellites.isEmpty ? "WAITING" : "HISTORY",
                            tint: ready && model.connected ? .mintSignal : .amber)
                    }
                    if let fix = receiver?.fix { LabeledContent("Receiver fix", value: fix) }
                    if model.sky.satellites.isEmpty {
                        if let seen = receiver?.visible { LabeledContent("Receiver satellites", value: String(seen)) }
                        if let used = receiver?.used { LabeledContent("Receiver locked", value: String(used)) }
                    } else if let peak = model.sky.satellites.max(by: { $0.snr < $1.snr }), peak.snr > 0 {
                        LabeledContent("Strongest signal", value: "\(peak.id) · \(peak.snr) dB-Hz")
                    }
                    if let time = model.sky.received, model.connected {
                        Text("Positions received \(time.formatted(date: .abbreviated, time: .standard))")
                            .foregroundStyle(ready ? Color.quiet : Color.amber)
                    }
                    if !ready && !model.sky.satellites.isEmpty {
                        Text("Last verified sky map. Positions are not live.").foregroundStyle(Color.amber)
                    }
                }.font(.caption.monospacedDigit()).panel()
            }
        }
    }

    private var acquisition: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.paused {
                Button("Resume GNSS", systemImage: "play.fill") { model.paused = false }
            } else if model.status == "Offline" || model.status == "Connecting" {
                Label("Waiting for the paired host", systemImage: "wifi.exclamationmark")
            } else if model.snapshot.direct {
                if model.snapshot.telemetry == true {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text(model.sky.epoch == nil ? "Listening for satellite positions" : "Checking for a fresh report")
                            .font(.subheadline.bold())
                    }
                    Text("No fresh NAV-SAT positions from \(model.source?.name ?? "this card"). Pause other serial readers and check the receiver output and UART speed.").font(.footnote)
                    Button("Retry sky map", systemImage: "arrow.clockwise") { model.retrySky() }
                } else {
                    Text("Update the Windows mobile helper for direct satellite positions.")
                }
            } else {
                Text("This gateway needs a fresh NMEA GSV feed. For a Windows card, open Connect and select its direct PC connection.")
            }
        }.foregroundStyle(Color.quiet).panel()
    }

    @ViewBuilder private func sky(_ all: [Satellite], ready: Bool) -> some View {
        let systems = Set(all.map(key)).sorted()
        let hasUsage = !all.isEmpty && all.allSatisfy { $0.used != nil }
        let satellites = all.filter { (!systems.contains(system) || key($0) == system) &&
            (!hasUsage || !onlyUsed || $0.used == true) }
        Group {
            HStack(spacing: 12) {
                InstrumentValue(title: "In view", value: String(all.count), tint: .aqua)
                Divider()
                InstrumentValue(title: "Used", value: hasUsage ? String(all.filter { $0.used == true }.count) : "N/A", tint: .mintSignal)
                Divider()
                InstrumentValue(title: "Systems", value: String(systems.count), tint: .lavender)
            }.panel()
            VStack(alignment:.leading,spacing:15) {
                HStack {
                    InstrumentTag(title: model.paused ? "PAUSED" : !model.connected ? "DEMO SKY" :
                        ready ? "LIVE SKY" : "HISTORY", tint: ready && model.connected ? .mintSignal : .amber)
                    Spacer()
                    Menu {
                        Button("All systems") { system="All" }
                        ForEach(systems,id:\.self) { code in
                            Button(names[code] ?? code) { system=code }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text(systems.contains(system) ? names[system] ?? system : "All systems")
                            Image(systemName:"chevron.down").font(.caption)
                        }.font(.subheadline.bold())
                    }
                }
                GeometryReader { proxy in
                    let radius=proxy.size.width*0.43
                    let center=proxy.size.width/2
                    ZStack {
                        Circle().fill(RadialGradient(colors: [Color.aqua.opacity(0.12), Color.ink],
                            center: .center, startRadius: 1, endRadius: radius)).frame(width:radius*2)
                        ForEach(0..<36,id:\.self) { index in
                            Capsule().fill(Color.quiet.opacity(0.65)).frame(width:1.4,height: index % 3 == 0 ? 8 : 4)
                                .offset(y: -radius + 5).rotationEffect(.degrees(Double(index)*10))
                        }
                        ForEach(1...3,id:\.self) { n in
                            Circle().stroke(Color.quiet.opacity(0.32),style:.init(lineWidth:1,dash:n == 3 ? [] : [4,4]))
                                .frame(width:radius*2*Double(n)/3)
                        }
                        ForEach(0..<6,id:\.self) { i in
                            Rectangle().fill(Color.quiet.opacity(0.16)).frame(width:1,height:radius*2).rotationEffect(.degrees(Double(i)*30))
                        }
                        ForEach(0..<4,id:\.self) { i in
                            let angle=Double(i)*Double.pi/2
                            Text(["N","E","S","W"][i]).font(.caption.bold())
                                .position(x:center+sin(angle)*(radius+13),y:center-cos(angle)*(radius+13))
                        }
                        ForEach(SkyMarker.layout(satellites, center: center, radius: radius)) { marker in
                            let sat = marker.satellite
                            let color=palette[key(sat)] ?? .white
                            let position = marker.label ?? marker.point
                            let size: CGFloat = marker.label != nil || chosen == sat.id ? 21 : 7
                            if position != marker.point {
                                Path { path in
                                    path.move(to: marker.point)
                                    path.addLine(to: position)
                                }.stroke(color.opacity(0.72), lineWidth: 1).allowsHitTesting(false)
                                Circle().fill(color).frame(width: 5, height: 5)
                                    .position(marker.point).allowsHitTesting(false)
                            }
                            Button { chosen=sat.id } label: {
                                Text(size > 7 ? String(sat.id.dropFirst(2)) : "").font(.system(size:10,weight:.bold,design:.rounded))
                                    .foregroundStyle((sat.used ?? (sat.snr>0)) ? Color.ink : color).frame(width:size,height:size)
                                    .background((sat.used ?? (sat.snr>0)) ? color : Color.ink,in:Circle())
                                    .overlay(Circle().stroke(chosen == sat.id ? Color.white : color,lineWidth:chosen == sat.id ? 3 : 1))
                            }.accessibilityLabel("\(sat.id), elevation \(sat.el), azimuth \(sat.az), \(sat.snr) dB-Hz")
                                .zIndex(chosen == sat.id ? 3 : sat.used == true ? 2 : 1)
                                .position(position)
                        }
                    }.frame(width:proxy.size.width,height:proxy.size.width)
                }.aspectRatio(1,contentMode:.fit).frame(maxWidth:460).frame(maxWidth:.infinity)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { legend(systems) }
                    LazyVGrid(columns:[GridItem(.adaptive(minimum: 86))]) { legend(systems) }
                }
                if hasUsage {
                    Toggle("Used in fix only",isOn:$onlyUsed).font(.subheadline)
                }
                if let s=satellites.first(where:{$0.id==chosen}) {
                    Text("\(s.id)   Az \(s.az)°   El \(s.el)°   \(s.snr) dB-Hz").font(.subheadline.monospacedDigit())
                } else if satellites.isEmpty {
                    Text("No satellites match these filters.").font(.caption).foregroundStyle(Color.quiet)
                } else if hasUsage {
                    Text("Filled markers are used in the fix. Tap for details.").font(.caption).foregroundStyle(Color.quiet)
                } else { Text("Tap a satellite for azimuth and elevation.").font(.caption).foregroundStyle(Color.quiet) }
            }.panel()
            VStack(alignment:.leading,spacing:10) {
                Text("SIGNAL STRENGTH · dB-Hz").eyebrow()
                ForEach(satellites.sorted(by:{$0.snr == $1.snr ? $0.id < $1.id : $0.snr > $1.snr})) { s in
                    Button { chosen=s.id } label: {
                        HStack {
                            Text(s.id).frame(width:55,alignment:.leading)
                            ProgressView(value:min(1,Double(s.snr)/55)).tint(palette[key(s)] ?? .white)
                            Text(String(s.snr)).frame(width:32)
                        }.font(.subheadline.monospacedDigit()).frame(minHeight: 32)
                        if chosen == s.id {
                            Text("Azimuth \(s.az)° · Elevation \(s.el)°").font(.caption).foregroundStyle(Color.aqua)
                        }
                    }.buttonStyle(.plain)
                }
            }.panel()
        }
    }

    @ViewBuilder private func legend(_ systems: [String]) -> some View {
        ForEach(systems, id: \.self) { code in
            HStack(spacing: 4) {
                Circle().fill(palette[code] ?? Color.white).frame(width: 8, height: 8)
                Text(names[code] ?? code).font(.caption).fixedSize()
            }
        }
    }
}

struct ServoLab:View {
    @Environment(Monitor.self) private var model
    @State private var kind=Controller.pi
    @State private var noise=15.0
    @State private var drift=26.0
    @State private var gain=0.28
    @State private var initial=700.0
    @State private var saved=false
    private func slider(_ label:String,_ val:Binding<Double>,_ range:ClosedRange<Double>,_ unit:String) -> some View {
        VStack(spacing:4) {
            LabeledContent(label,value:String(format:"%.2f %@",val.wrappedValue,unit)).font(.subheadline.monospacedDigit())
            Slider(value:val,in:range).accessibilityLabel(label)
        }
    }
    var body:some View {
        let points=kind.simulate(drift:drift,noise:noise,gain:gain,initial:initial)
        VStack(alignment:.leading,spacing:12) {
            Text("SIMULATED PHASE · 1 Hz").eyebrow()
            Picker("Controller",selection:$kind) {
                ForEach(Controller.allCases) { c in Text(c.rawValue).tag(c) }
            }.pickerStyle(.segmented)
            Trace(points:points,color:.mintSignal).frame(height:185)
            Text("The simulation applies a 500 ppb limit. No hardware clock is adjusted.").font(.caption).foregroundStyle(Color.quiet)
        }.panel()
        VStack(alignment:.leading,spacing:12) {
            HStack { Text("Disturbances").font(.headline);Spacer();Button("Reset"){ noise=15;drift=26;gain=0.28;initial=700 } }
            slider("Initial offset",$initial,-4000...4000,"ns")
            slider("Frequency error",$drift,-200...200,"ppb")
            slider("Measurement noise",$noise,0...200,"ns")
            slider("Loop gain",$gain,0.02...0.9,"")
        }.panel()
        VStack(alignment:.leading,spacing:13) {
            Text("LAST 60 S · ABSOLUTE P95").eyebrow()
            ForEach(Controller.allCases) { c in
                let series=c.simulate(drift:drift,noise:noise,gain:gain,initial:initial)
                LabeledContent(c.rawValue,value:duration(Statistics(Array(series.suffix(60))).p95)).monospacedDigit()
            }
        }.panel()
        Button {
            do { try model.save(name:"Simulation · "+kind.rawValue,points:points); saved=true }
            catch { model.issue=error.localizedDescription }
        } label: { Label("Save simulation",systemImage:"tray.and.arrow.down").frame(maxWidth:.infinity) }
            .buttonStyle(.borderedProminent).foregroundStyle(Color.ink)
            .alert("Saved to Logbook",isPresented:$saved) { Button("OK"){} }
    }
}
