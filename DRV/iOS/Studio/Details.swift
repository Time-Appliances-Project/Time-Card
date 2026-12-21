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

struct SkyView:View {
    @Environment(Monitor.self) private var model
    @State private var system = "All"
    @State private var chosen: String?
    private let palette = ["GP":Color.aqua,"GA":Color.mintSignal,"GL":Color.amber,"GB":Color.lavender]
    private let names = ["GP":"GPS","GA":"Galileo","GL":"GLONASS","GB":"BeiDou","GN":"Mixed"]
    private func key(_ s:Satellite) -> String { String(s.id.prefix(2)) }
    var body:some View {
        let all=model.snapshot.satellites
        let satellites=all.filter { system == "All" || key($0) == system }
        if let card=model.snapshot.clocks.first(where: { $0.fix != nil || $0.visible != nil }) ?? model.device {
            VStack(alignment:.leading,spacing:12) {
                Text(card.name).font(.headline)
                HStack {
                    Label(card.fix ?? "Fix unknown",systemImage:"location")
                        .foregroundStyle(Color.quiet)
                    Spacer()
                    if let n=card.visible { Text("\(n) visible") }
                    if let n=card.used { Text("\(n) used") }
                }.font(.subheadline)
            }.panel()
        }
        if all.isEmpty {
            ContentUnavailableView("No satellite positions",systemImage:"antenna.radiowaves.left.and.right",description:Text("Provide a fresh NMEA GSV stream at the gateway. Receiver totals alone cannot locate satellites."))
        } else {
            VStack(alignment:.leading,spacing:15) {
                HStack {
                    Text(model.connected ? "GATEWAY RECEIVER" : "DEMO RECEIVER").eyebrow()
                    Spacer()
                    Menu(names[system] ?? system) {
                        Button("All") { system="All" }
                        ForEach(Set(all.map(key)).sorted(),id:\.self) { code in
                            Button(names[code] ?? code) { system=code }
                        }
                    }
                }
                GeometryReader { proxy in
                    let radius=proxy.size.width*0.43
                    let center=proxy.size.width/2
                    ZStack {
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
                        ForEach(satellites) { sat in
                            let angle=Double(sat.az)*Double.pi/180
                            let distance=Double(90-sat.el)/90*radius
                            let color=palette[key(sat)] ?? .white
                            Button { chosen=sat.id } label: {
                                Text(String(sat.id.dropFirst(2))).font(.system(size:10,weight:.bold,design:.rounded))
                                    .foregroundStyle(sat.snr>0 ? Color.ink : color).frame(width:23,height:23)
                                    .background(sat.snr>0 ? color : Color.ink,in:Circle())
                                    .overlay(Circle().stroke(chosen == sat.id ? Color.white : color,lineWidth:chosen == sat.id ? 3 : 1))
                            }.accessibilityLabel("\(sat.id), elevation \(sat.el), azimuth \(sat.az)")
                                .position(x:center+sin(angle)*distance,y:center-cos(angle)*distance)
                        }
                    }.frame(width:proxy.size.width,height:proxy.size.width)
                }.aspectRatio(1,contentMode:.fit).frame(maxWidth:460).frame(maxWidth:.infinity)
                if let s=satellites.first(where:{$0.id==chosen}) {
                    Text("\(s.id)    Az \(s.az)°    El \(s.el)°    \(s.snr) dB-Hz").font(.callout.monospacedDigit())
                } else { Text("Tap a satellite for azimuth and elevation.").font(.caption).foregroundStyle(Color.quiet) }
            }.panel()
            VStack(alignment:.leading,spacing:10) {
                Text("SIGNAL STRENGTH · dB-Hz").eyebrow()
                ForEach(satellites.sorted(by:{$0.snr>$1.snr})) { s in
                    Button { chosen=s.id } label: {
                        HStack {
                            Text(s.id).frame(width:55,alignment:.leading)
                            ProgressView(value:min(1,Double(s.snr)/55)).tint(palette[key(s)] ?? .white)
                            Text(String(s.snr)).frame(width:32)
                        }.font(.subheadline.monospacedDigit())
                    }.buttonStyle(.plain)
                }
            }.panel()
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
