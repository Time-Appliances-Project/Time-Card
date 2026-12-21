/* SPDX-License-Identifier: BSD-3-Clause */
import Charts
import SwiftUI
import simd

struct MotionWorkspaceView: View {
    @EnvironmentObject private var monitor: TimeCardMonitor
    @EnvironmentObject private var lab: DeviceLabMonitor
    @State private var exportMessage = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("Motion laboratory", systemImage: "gyroscope").font(.title2.bold())
                Spacer()
                Toggle("Automatic IMU readings", isOn: Binding(
                    get: { lab.automaticMotionEnabled },
                    set: { lab.setAutomaticMotionEnabled($0) }
                ))
                .toggleStyle(.switch)
                .help("Start on connection. This preference is saved across app restarts.")
                Menu("Export") {
                    Button("Motion CSV") { exportMessage = DeviceLabExport.csv(MotionStatistics.csv(lab.motionSamples), name: "TimeCard-motion.csv") }
                    Button("Motion JSON") { exportMessage = DeviceLabExport.json(lab.motionSamples, name: "TimeCard-motion.json") }
                }.disabled(lab.motionSamples.isEmpty)
            }
            Text(lab.supportsMotion ? lab.motionMessage : "Fused motion requires active driver 26 (ABI v11) and a supported Meta, Celestica or WiWi sensor route.")
                .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            Text("Enabled by default on connection, even on other pages. Readings pause during GNSS reception and other card operations, then resume automatically. Turn off to stop sampling and disable automatic startup.")
                .font(.caption).foregroundStyle(.secondary)
            TimelineView(.periodic(from: .now, by: 0.25)) { context in
                let orientation = lab.motionSamples.last { $0.quaternion != nil }
                let fresh = lab.motionRunning && orientation?.isFresh(at: context.date) == true
                let rotation = fresh ? orientation?.quaternion : nil
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label("3D orientation", systemImage: "cube.transparent").font(.headline)
                            Spacer()
                            Text(fresh ? "LIVE" : "NO FRESH ORIENTATION")
                                .font(.caption.bold()).foregroundStyle(fresh ? .green : .orange)
                        }
                        let frame = MotionFrame(windows: false, profile: monitor.snapshot.map { Int($0.boardProfile) }, chip: orientation?.sensorName)
                        MotionBoardScene(quaternion: rotation, frame: frame)
                            .id(monitor.selectedServiceID).frame(minHeight: 240, idealHeight: 290)
                        Text(frame.hint)
                            .font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity)
                    VStack(spacing: 10) {
                        let angles = rotation?.eulerDegrees
                        PeripheralMetric(title: "ROLL / PITCH / YAW", value: angles.map { String(format: "%.1f° / %.1f° / %.1f°", $0.x, $0.y, $0.z) } ?? "Unavailable", detail: "Fused quaternion, sensor coordinate frame", color: .cyan)
                        PeripheralMetric(title: "FUSION ACCURACY", value: fresh ? ["Unreliable", "Low", "Medium", "High"][Int(orientation!.fusionAccuracy)] : "Unavailable", detail: "Sensor-reported calibration, not a mounting calibration", color: .purple)
                        let linear = lab.motionSamples.last { $0.linearAcceleration != nil }
                        let liveLinear = lab.motionRunning && linear?.isFresh(at: context.date) == true ? linear?.linearAcceleration : nil
                        PeripheralMetric(title: "LINEAR ACCELERATION", value: liveLinear.map { String(format: "%.3f m/s²", $0.magnitude) } ?? "Unavailable", detail: liveLinear.map { String(format: "X %.3f   Y %.3f   Z %.3f", $0.x, $0.y, $0.z) } ?? "Gravity-compensated sensor report required", color: .orange)
                    }.frame(width: 310)
                }
                MotionVibrationPanel(now: context.date)
            }
            Text("BNO08x requests 4 Hz reports; host polling and bus traffic can reduce the effective rate. This low-rate motion trend is not a calibrated vibration analyzer and cannot resolve high-frequency vibration. Sensor subscriptions are volatile. Time Card clock settings are unchanged.")
                .font(.caption).foregroundStyle(.secondary)
            if !exportMessage.isEmpty { Text(exportMessage).font(.caption).textSelection(.enabled) }
        }.padding(20).background(.background.opacity(0.8), in: RoundedRectangle(cornerRadius: 18))
    }
}

struct MotionVibrationPanel: View {
    @EnvironmentObject private var lab: DeviceLabMonitor
    var now: Date = .now
    private struct Point: Identifiable {
        let id: Int; let date: Date; let value: Double; let segment: Int
    }
    private var points: [Point] {
        var previous: Date?; var segment = 0; var result: [Point] = []
        for (index, sample) in lab.motionSamples.enumerated() {
            guard let value = sample.vibration, (0...60).contains(now.timeIntervalSince(sample.timestamp)) else { continue }
            if let previous, sample.timestamp.timeIntervalSince(previous) > 2 { segment += 1 }
            result.append(Point(id: index, date: sample.timestamp, value: value, segment: segment))
            previous = sample.timestamp
        }
        return result
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Vibration trend", systemImage: "waveform.path").font(.headline)
                let state = MotionStatistics.readoutState(lab.motionSamples, running: lab.motionRunning, now: now)
                Text(state.rawValue).font(.caption.bold()).foregroundStyle(state == .live ? .green : .orange)
                Spacer()
                Text("60 s RMS: " + (MotionStatistics.rms(lab.motionSamples, now: now).map { String(format: "%.4f m/s²", $0) } ?? "Unavailable"))
                    .monospacedDigit()
            }
            Chart(points) { point in
                LineMark(x: .value("Time", point.date), y: .value("Linear acceleration", point.value), series: .value("Segment", point.segment))
                    .foregroundStyle(.orange).lineStyle(.init(lineWidth: 2))
                PointMark(x: .value("Time", point.date), y: .value("Linear acceleration", point.value)).foregroundStyle(.orange).symbolSize(10)
            }
            .chartXScale(domain: now.addingTimeInterval(-60)...now)
            .chartYScale(domain: 0...max(0.02, (points.map(\.value).max() ?? 0) * 1.15))
            .chartYAxisLabel("m/s², |linear acceleration|")
            .frame(height: 180)
            .overlay { if points.isEmpty { Text("No valid linear-acceleration samples").foregroundStyle(.secondary) } }
            Text("\(points.count) measured samples in the last 60 seconds. Gaps over two seconds are not joined. Missing readings are never filled with zero.")
                .font(.caption).foregroundStyle(.secondary)
            if let last = points.last {
                Text("Latest sample: \(last.date.formatted(date: .omitted, time: .standard)). " +
                     (MotionStatistics.observedRate(lab.motionSamples, now: now).map { String(format: "Observed average: %.2f Hz, including gaps. ", $0) } ?? "At least two chronological samples are needed to measure cadence. ") +
                     "RMS includes retained samples in this window; it is not a live reading when acquisition is paused.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct MotionBoardScene: View {
    let quaternion: MotionQuaternion?
    let frame: MotionFrame
    var isSnapshot = false

    var body: some View {
        MotionOrbit(frame: frame, attitude: frame.attitude(quaternion), isSnapshot: isSnapshot)
            .id(frame)
    }
}

private struct MotionOrbit: View {
    let frame: MotionFrame
    let attitude: simd_quatd?
    let isSnapshot: Bool
    @State private var orbit: SIMD2<Double>?
    @GestureState private var drag = CGSize.zero

    var body: some View {
        let angles = orbit ?? frame.camera(for: attitude)
        let camera = simd_quatd(angle: angles.y + Double(drag.height) * 0.008, axis: [1,0,0]) *
            simd_quatd(angle: angles.x + Double(drag.width) * 0.008, axis: [0,1,0])
        let rotation = camera * (attitude ?? simd_quatd(angle: 0, axis: [0,0,1]))
        ZStack {
            GeometryReader { geometry in
                CardViewport(rotation: rotation, aspect: geometry.size.width / max(1, geometry.size.height))
                    .allowsHitTesting(false)
            }
            Canvas { context, size in
                let origin = CGPoint(x: 35, y: size.height - 36)
                for (axis, color, label) in [(SIMD3<Double>(1,0,0), Color.red, "X"), (SIMD3<Double>(0,1,0), .green, "Y"), (SIMD3<Double>(0,0,1), .cyan, "Z")] {
                    let p = rotation.act(axis)
                    var path = Path()
                    path.move(to: origin)
                    path.addLine(to: CGPoint(x: origin.x + p.x*20, y: origin.y - p.y*20))
                    context.stroke(path, with: .color(color), lineWidth: 2)
                    context.draw(Text(label).font(.caption.bold()).foregroundColor(color),
                        at: CGPoint(x: origin.x + p.x*28, y: origin.y - p.y*28))
                }
            }
            if attitude == nil || isSnapshot {
                VStack {
                    HStack {
                        Spacer()
                        Text(attitude == nil ? "REFERENCE · NO ORIENTATION" : "IMU SNAPSHOT")
                            .font(.caption2.bold()).padding(6).background(.regularMaterial, in: Capsule())
                    }
                    Spacer()
                }.padding(8)
            }
        }
        .background(.black.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
        .gesture(DragGesture().updating($drag) { value, state, _ in state = value.translation }
            .onEnded { orbit = angles + SIMD2(Double($0.translation.width), Double($0.translation.height)) * 0.008 })
        .onChange(of: attitude != nil, initial: true) { _, valid in
            if valid && orbit == nil { orbit = frame.camera(for: attitude) }
        }
        .onTapGesture(count: 2) { orbit = frame.camera(for: attitude) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(attitude == nil ? "Reference Time Card. No fresh orientation available" : isSnapshot ? "Time Card orientation snapshot" : "Live Time Card orientation")
    }
}
