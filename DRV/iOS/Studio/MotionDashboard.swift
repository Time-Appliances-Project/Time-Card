// SPDX-License-Identifier: BSD-3-Clause
import CoreMotion
import SceneKit
import SwiftUI

struct MotionDashboard: View {
    @Environment(Monitor.self) private var model
    let active: Bool
    @State private var selectedSource: IMUSource?
    @State private var local: IMUReading?
    @State private var deviceIssue: String?
    @State private var elapsed = 0.0
    @State private var preview: IMUReading = .demo(seconds: 0)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var source: IMUSource {
        selectedSource ?? .initial(connected: model.connected, isPhone: UIDevice.current.userInterfaceIdiom == .phone)
    }
    private var useDevice: Bool { source == .device }
    private var running: Bool { active && !model.paused }
    private var deviceName: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }
    private var sourceName: String {
        switch source {
        case .device: "This \(deviceName)"
        case .demo: "Simulated card"
        case .card: "Time Card"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("IMU source", systemImage: "gyroscope").font(.headline)
                Spacer()
                Menu {
                    Button(model.connected ? "Time Card" : "Simulated card") {
                        selectedSource = model.connected ? .card : .demo
                        local = nil
                        deviceIssue = nil
                    }
                    Button("This \(deviceName)") { selectedSource = .device }
                } label: {
                    HStack(spacing: 5) {
                        Text(sourceName)
                        Image(systemName: "chevron.down")
                    }.font(.subheadline.bold())
                }.accessibilityLabel("Motion source")
                    .accessibilityValue(sourceName)
            }
            if source == .card {
                Menu {
                    ForEach(model.snapshot.clocks) { clock in
                        Button("\(clock.name) · \(clock.id)") { model.selection = clock.id }
                    }
                } label: {
                    HStack {
                        Text(model.device.map { model.snapshot.direct ? $0.name : "\($0.name) · \($0.id)" } ?? "Select clock")
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down")
                    }.font(.subheadline)
                }
            }
            if source == .card {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let stale = model.paused || model.status != "Live" || !IMUReading.isRecent(
                        received: model.receipt, now: context.date, interval: model.interval)
                    instruments(stale ? nil : model.device?.imu, stale: stale)
                }
            } else {
                instruments(useDevice ? local : preview, stale: false)
            }
        }
        .task(id: "\(source.rawValue)-\(running)-\(reduceMotion)") {
            guard running else { return }
            switch source {
            case .device: await sampleDevice()
            case .demo:
                guard !reduceMotion else { return }
                let start = ContinuousClock.now
                let base = elapsed
                while !Task.isCancelled {
                    let delta = start.duration(to: .now).components
                    elapsed = base + Double(delta.seconds) + Double(delta.attoseconds) * 1e-18
                    preview = .demo(seconds: elapsed)
                    try? await Task.sleep(for: .milliseconds(50))
                }
            case .card: break
            }
        }
    }

    @ViewBuilder private func instruments(_ reading: IMUReading?, stale: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(reading?.chip ?? "Reference pose").font(.subheadline.bold())
                Spacer()
                Text(model.paused ? "PAUSED" : stale ? "STALE" : reading == nil ? "NO DATA" :
                     source == .demo ? "SIMULATED" : source == .device ? "ON DEVICE" : "LIVE CARD")
                    .font(.caption2.bold()).tracking(1)
                    .foregroundStyle(source == .demo || stale || model.paused || reading == nil ? Color.amber : Color.mintSignal)
            }
            if source == .card {
                Label("\(model.snapshot.direct ? "Direct" : model.receipt == nil ? "Host" : "Via gateway") · \(model.address ?? "")",
                      systemImage: "desktopcomputer").monospacedDigit().font(.footnote).foregroundStyle(Color.aqua)
            } else if useDevice {
                Label("Source: this \(deviceName)’s sensors", systemImage: "gyroscope")
                    .font(.footnote).foregroundStyle(Color.aqua)
            } else {
                Label("Simulated motion", systemImage: "cube").font(.footnote).foregroundStyle(Color.amber)
            }
            BoardOrbit(reading: reading, relative: useDevice)
                .id(source.rawValue + (source == .card ? model.selection : ""))
            if reading == nil {
                Text(useDevice ? deviceIssue ?? "Waiting for device motion…" :
                        stale ? "Waiting for a fresh card snapshot." :
                        "No IMU for this clock. Select a supported card and enable --imu on the gateway.")
                    .font(.footnote).foregroundStyle(Color.amber)
            }
        }.panel()
        if let reading {
            AxisReadout(reading: reading)
        }
        Text(source == .device ? "Motion is measured by this \(deviceName) and stays on this device. Reset centers the model at the current pose." :
             source == .demo ? "Simulated motion. Choose This \(deviceName) to use its sensors." :
             "Time Card samples use the sensor axes. Refresh delay: \(model.interval) s.")
            .font(.footnote).foregroundStyle(Color.quiet)
    }

    @MainActor private func sampleDevice() async {
        local = nil
        deviceIssue = nil
        let motion = CMMotionManager()
        guard motion.isDeviceMotionAvailable else {
            deviceIssue = "Motion sensors are unavailable on this device. Choose another source."
            return
        }
        motion.deviceMotionUpdateInterval = 1.0 / 30
        let frames = CMMotionManager.availableAttitudeReferenceFrames()
        motion.startDeviceMotionUpdates(using: frames.contains(.xArbitraryCorrectedZVertical)
            ? .xArbitraryCorrectedZVertical : .xArbitraryZVertical)
        defer { motion.stopDeviceMotionUpdates() }
        var previousTimestamp: TimeInterval?
        var lastUpdate = ContinuousClock.now
        while !Task.isCancelled {
            if let data = motion.deviceMotion, data.timestamp != previousTimestamp {
                previousTimestamp = data.timestamp
                lastUpdate = .now
                let q = data.attitude.quaternion
                let u = data.userAcceleration, g = data.gravity, r = data.rotationRate
                let gravity = SIMD3(g.x, g.y, g.z) * 9.80665
                let linear = SIMD3(u.x, u.y, u.z) * 9.80665
                let field = data.magneticField.field
                let sample = IMUReading(chip: "\(deviceName) IMU",
                    quaternion: .init(x: q.x, y: q.y, z: q.z, w: q.w),
                    acceleration: .init(gravity + linear), linear: .init(linear), gravity: .init(gravity),
                    gyro: .init(SIMD3(r.x, r.y, r.z) * (180 / .pi)),
                    magnetic: data.magneticField.accuracy == .uncalibrated ? nil :
                        MotionVector(x: field.x, y: field.y, z: field.z))
                local = sample.valid ? sample : nil
            } else if lastUpdate.duration(to: .now) > .seconds(1) {
                local = nil
                deviceIssue = "No fresh motion readings. Check Motion & Fitness access in Settings."
            }
            try? await Task.sleep(for: .milliseconds(33))
        }
    }
}

private struct AxisReadout: View {
    let reading: IMUReading
    var body: some View {
        VStack(spacing: 12) {
            if let angles = reading.quaternion.eulerDegrees {
                HStack(spacing: 4) {
                    angle("ROLL", angles.x, .aqua)
                    Divider().frame(height: 32)
                    angle("PITCH", angles.y, .mintSignal)
                    Divider().frame(height: 32)
                    angle("YAW", angles.z, .lavender)
                }
            }
            Divider()
            Grid(alignment: .trailing, horizontalSpacing: 6, verticalSpacing: 9) {
                GridRow {
                    Text("SENSOR").gridColumnAlignment(.leading).foregroundStyle(Color.quiet)
                    Text("X").foregroundStyle(Color.aqua).frame(maxWidth: .infinity, alignment: .trailing)
                    Text("Y").foregroundStyle(Color.mintSignal).frame(maxWidth: .infinity, alignment: .trailing)
                    Text("Z").foregroundStyle(Color.lavender).frame(maxWidth: .infinity, alignment: .trailing)
                }.font(.caption.bold())
                vector("Acceleration", "m/s²", reading.acceleration)
                vector("Linear", "m/s²", reading.linear)
                vector("Gravity", "m/s²", reading.gravity)
                vector("Gyroscope", "°/s", reading.gyro)
                vector("Magnetic", "µT", reading.magnetic)
            }
            .font(.footnote.monospacedDigit())
            .lineLimit(1).minimumScaleFactor(0.65)
            .frame(maxWidth: .infinity)
            if reading.temperature != nil || reading.calibration != nil {
                Divider()
                HStack {
                    if let t = reading.temperature { Label(String(format: "%.1f °C", t), systemImage: "thermometer.medium") }
                    Spacer()
                    if let level = reading.calibration { Text("Calibration  \(level)/3") }
                }.font(.footnote.monospacedDigit()).foregroundStyle(Color.quiet)
            }
        }.panel()
    }

    private func angle(_ name: String, _ value: Double, _ color: Color) -> some View {
        VStack(spacing: 5) {
            Text(name).eyebrow()
            Text(String(format: "%.1f°", value))
                .font(.title3.monospacedDigit().bold()).foregroundStyle(color)
                .lineLimit(1).minimumScaleFactor(0.6)
        }.frame(maxWidth: .infinity).accessibilityElement(children: .combine)
    }

    @ViewBuilder private func vector(_ title: String, _ unit: String, _ v: MotionVector?) -> some View {
        if let v {
            GridRow {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).fontWeight(.medium)
                    Text(unit).font(.caption2).foregroundStyle(Color.quiet)
                }.frame(minWidth: 82, alignment: .leading)
                Text(String(format: "%.2f", v.x))
                Text(String(format: "%.2f", v.y))
                Text(String(format: "%.2f", v.z))
            }.accessibilityElement(children: .ignore)
             .accessibilityLabel("\(title), X \(v.x.formatted()), Y \(v.y.formatted()), Z \(v.z.formatted()) \(unit)")
        }
    }
}

private struct BoardOrbit: View {
    let reading: IMUReading?
    let relative: Bool
    @State private var camera: simd_quatd?
    @State private var orbit = SIMD2<Double>.zero
    @GestureState private var drag = CGSize.zero
    @State private var zoom = 1.0
    @GestureState private var pinch = 1.0

    private var frame: MotionFrame { reading?.frame ?? .sensor }
    private var attitude: simd_quatd? { frame.attitude(reading?.quaternion) }
    private var initialView: simd_quatd {
        let offset = simd_quatd(angle: -0.15, axis: [1, 0, 0]) * simd_quatd(angle: 0.25, axis: [0, 1, 0])
        if relative, let attitude { return offset * attitude.inverse }
        if frame == .wiwi, let attitude {
            let aim = frame.camera(for: attitude)
            return simd_quatd(angle: aim.y, axis: [1,0,0]) * simd_quatd(angle: aim.x, axis: [0,1,0])
        }
        return offset
    }

    private func reset() {
        camera = initialView
        orbit = .zero
        zoom = 1
    }

    private func bounded(_ z: Double) -> Double { min(3, max(0.75, z)) }

    var body: some View {
        let angles = orbit + SIMD2<Double>(drag.width, drag.height) * 0.01
        let rotation = simd_quatd(angle: angles.y, axis: [1,0,0])
            * simd_quatd(angle: angles.x, axis: [0,1,0]) * (camera ?? initialView)
            * (attitude ?? simd_quatd(angle: 0, axis: [0,0,1]))
        VStack(spacing: 6) {
            GeometryReader { geo in
                CardScene(rotation: rotation, aspect: geo.size.width / max(1, geo.size.height),
                          zoom: bounded(zoom * pinch))
                    .allowsHitTesting(false)
                    .frame(width: geo.size.width, height: geo.size.height)
            }
            .frame(height: 216)
            .background(RadialGradient(colors: [Color.aqua.opacity(0.13), Color.ink],
                                       center: .center, startRadius: 10, endRadius: 210))
            .clipShape(RoundedRectangle(cornerRadius: 13))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 12)
                .updating($drag) { value, state, _ in state = value.translation }
                .onEnded { orbit += SIMD2<Double>($0.translation.width, $0.translation.height) * 0.01 })
            .simultaneousGesture(MagnifyGesture()
                .updating($pinch) { value, state, _ in state = Double(value.magnification) }
                .onEnded { zoom = bounded(zoom * $0.magnification) })
            .onTapGesture(count: 2, perform: reset)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(reading.map { "3D Time Card, \($0.chip)" } ?? "Reference Time Card, no orientation")
            HStack {
                Text("Drag to rotate · Pinch to zoom").foregroundStyle(Color.quiet)
                Spacer()
                Button { orbit.x += .pi } label: { Text("Flip").frame(minWidth: 44, minHeight: 44) }
                Button(action: reset) { Text("Reset").frame(minWidth: 44, minHeight: 44) }
            }.font(.caption.weight(.medium)).buttonStyle(.borderless)
        }
        .onChange(of: reading?.chip, initial: true) { _, _ in reset() }
    }
}

private struct CardScene: UIViewRepresentable {
    let rotation: simd_quatd
    let aspect, zoom: Double

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = .clear
        view.isOpaque = false
        view.antialiasingMode = .multisampling4X
        view.rendersContinuously = false
        if let folder = Bundle.main.resourceURL, let card = try? CardModel.node(in: folder) {
            card.name = "TimeCard"
            view.scene = CardModel.scene(card: card)
            view.pointOfView = view.scene?.rootNode.childNodes.first { $0.camera != nil }
        } else {
            let label = UILabel()
            label.text = "Time Card model unavailable"
            label.textAlignment = .center
            label.frame = view.bounds
            label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(label)
        }
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        guard let card = view.scene?.rootNode.childNode(withName: "TimeCard", recursively: false) else { return }
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        card.simdOrientation = simd_quatf(vector: SIMD4<Float>(rotation.vector))
        view.pointOfView?.camera?.orthographicScale = CardModel.scale(rotation, aspect: aspect) / zoom
        SCNTransaction.commit()
    }
}
