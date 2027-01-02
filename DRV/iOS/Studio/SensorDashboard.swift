// SPDX-License-Identifier: BSD-3-Clause
import SwiftUI
import Charts

struct SensorDashboard: View {
    @Environment(Monitor.self) private var model
    @State private var selected = "board1"

    private var card: DeviceClock? {
        model.device
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            // A scheduled timeline tick can precede the most recent network delivery.
            let now = Date()
            let values = model.sensors.values
            let currentIDs = Set(values.keys.filter { id in
                !model.paused && (!model.connected || (model.status == "Live" &&
                    model.sensors.current(id, sampled: model.snapshot.sampled, at: now, interval: model.interval)))
            })
            if let channel = SensorChannel.all.first(where: { values[$0.id] != nil }) {
                let current = SensorChannel.all.first { $0.id == selected && values[selected] != nil } ?? channel
                VStack(spacing: 14) {
                    trend(current, values: values, fresh: currentIDs.contains(current.id))
                    group("Board temperature", "thermometer.medium", .amber, SensorChannel.temperatures, values, current.id, currentIDs)
                    group("Environment", "humidity", .aqua, SensorChannel.air, values, current.id, currentIDs)
                    group("Power rails", "bolt.fill", .mintSignal, SensorChannel.rails, values, current.id, currentIDs)
                    Text("Tap any measurement to chart it. A clock marks the last valid reading, not a live sample.").font(.footnote).foregroundStyle(Color.quiet)
                }
            } else {
                ContentUnavailableView("No current sensor readings", systemImage: "sensor",
                    description: Text(model.paused ? "Resume monitoring to refresh the board." :
                        model.oscillator == .mro50 ? "This ART card has not reported board measurements. See Atomic for its oscillator status." :
                        !model.connected ? "Choose WiWi Time Card to explore the sensor demo." :
                        model.snapshot.telemetry == true ? "Waiting for a valid sample from this card." :
                        "Connect to a Windows Time Card with a telemetry-enabled helper."))
            }
        }
    }

    private func trend(_ metric: SensorChannel, values: [String: Double], fresh: Bool) -> some View {
        let samples = model.sensors.samples.suffix(90).filter { $0.values[metric.id] != nil }
        let numbers = samples.compactMap { $0.values[metric.id] }
        let lo = numbers.min() ?? 0, hi = numbers.max() ?? 0
        let padding = max(0.05, (hi - lo) * 0.2)
        let color = colorFor(metric)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(metric.name.uppercased()).eyebrow()
                Spacer()
                InstrumentTag(title: model.paused ? "PAUSED" : !model.connected ? "DEMO" : fresh ? "LIVE" : "LAST VALID",
                              tint: model.connected && fresh ? .mintSignal : .amber)
            }
            if let value = values[metric.id] {
                Text(format(value, metric)).font(.system(size: 38, weight: .semibold, design: .rounded))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
                    .foregroundStyle(fresh ? Color.white : Color.quiet)
            }
            if model.connected, let last = model.sensors.latest[metric.id] {
                Text("Received \(last.received.formatted(date: .abbreviated, time: .standard))")
                    .font(.caption.monospacedDigit()).foregroundStyle(fresh ? Color.quiet : Color.amber)
            }
            if numbers.count > 1 {
                Chart(samples) { sample in
                    if let value = sample.values[metric.id] {
                        AreaMark(x: .value("Sample", sample.id), yStart: .value("Base",lo-padding), yEnd: .value(metric.name,value))
                            .foregroundStyle(LinearGradient(colors: [color.opacity(0.26), .clear], startPoint: .top, endPoint: .bottom))
                        LineMark(x: .value("Sample",sample.id),y: .value(metric.name,value))
                            .foregroundStyle(color).lineStyle(.init(lineWidth: 2))
                    }
                }.chartYScale(domain: (lo-padding)...(hi+padding))
                    .chartYAxis(.hidden).chartXAxis(.hidden).frame(height: 88)
                HStack {
                    Text("Low \(format(lo,metric))")
                    Spacer()
                    Text("High \(format(hi,metric))")
                }.font(.caption.monospacedDigit()).foregroundStyle(Color.quiet)
            } else {
                Text(fresh ? "Collecting samples…" : "Waiting for fresh measurements").font(.caption).foregroundStyle(Color.quiet).frame(height: 74)
            }
            let span = (samples.last?.id.timeIntervalSince(samples.first?.id ?? .now) ?? 0).rounded()
            let count = samples.count == 1 ? "1 sample" : "\(samples.count) samples"
            Text("\(card?.name ?? "Time Card") · \(count) · \(span, specifier: "%.0f") s")
                .font(.caption).foregroundStyle(Color.quiet)
        }.panel(color.opacity(0.10))
    }

    private func colorFor(_ channel: SensorChannel) -> Color {
        if SensorChannel.air.contains(where: { $0.id == channel.id }) { return .aqua }
        return channel.unit == "°C" ? .amber : .mintSignal
    }

    @ViewBuilder private func group(_ name: String, _ icon: String, _ tint: Color,
                                    _ channels: [SensorChannel], _ values: [String: Double], _ current: String, _ currentIDs: Set<String>) -> some View {
        let available = channels.filter { values[$0.id] != nil }
        if !available.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Label(name, systemImage: icon).font(.headline).foregroundStyle(tint).padding(.bottom, 5)
                ForEach(available) { channel in
                    if let value = values[channel.id] {
                        Button { selected = channel.id } label: {
                            HStack(spacing: 10) {
                                Text(channel.name)
                                Spacer(minLength: 2)
                                if !currentIDs.contains(channel.id) {
                                    Image(systemName: "clock").foregroundStyle(Color.amber).accessibilityLabel("Last valid reading")
                                }
                                Text(format(value,channel)).monospacedDigit().bold()
                                    .foregroundStyle(currentIDs.contains(channel.id) ? Color.white : Color.quiet)
                                Image(systemName: channel.id == current ? "chart.xyaxis.line" : "chevron.right")
                                    .font(.caption2).foregroundStyle(channel.id == current ? tint : Color.quiet)
                            }.padding(.horizontal, 10).frame(minHeight: 44)
                                .background(channel.id == current ? tint.opacity(0.12) : Color.ink.opacity(0.36),
                                            in: RoundedRectangle(cornerRadius: 10))
                        }.buttonStyle(.plain).accessibilityAddTraits(channel.id == current ? .isSelected : [])
                    }
                }
            }.font(.subheadline).panel()
        }
    }

    private func format(_ value: Double, _ channel: SensorChannel) -> String {
        String(format: channel.unit == "V" || channel.unit == "A" ? "%.3f" : "%.2f",value) + " " + channel.unit
    }
}
