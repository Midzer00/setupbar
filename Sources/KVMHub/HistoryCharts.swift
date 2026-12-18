import Charts
import SwiftUI

/// Anything a history chart can plot over time.
protocol TimedSample {
    var date: Date { get }
}

extension BatteryManager.Sample: TimedSample {}

/// One metric over time. Single series, so the card title names it and there is no legend;
/// hovering shows a crosshair with the exact value.
struct HistoryChart<Sample: TimedSample>: View {
    let title: String
    let headline: String
    let symbol: String
    let color: Color
    let samples: [Sample]
    let value: (Sample) -> Double?
    let format: (Double) -> String
    var domain: ClosedRange<Double>? = nil
    /// A fixed time window (live charts fill it from the right); nil spans the samples.
    var window: TimeInterval? = nil
    var reference: (value: Double, label: String)? = nil
    var area = false

    @State private var selected: Date?

    private var points: [(date: Date, value: Double)] {
        samples.compactMap { s in value(s).map { (s.date, $0) } }
    }

    private var selectedPoint: (date: Date, value: Double)? {
        guard let selected else { return nil }
        return points.min { abs($0.date.timeIntervalSince(selected)) < abs($1.date.timeIntervalSince(selected)) }
    }

    var body: some View {
        Card {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.callout).foregroundStyle(.secondary)
                    Text(selectedPoint.map { format($0.value) } ?? headline)
                        .font(.system(size: 22, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                }
                Spacer()
                if let p = selectedPoint {
                    Text(p.date, format: .dateTime.hour().minute())
                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                } else {
                    Image(systemName: symbol).foregroundStyle(color)
                }
            }

            if points.count < 2 {
                ContentUnavailableView("Veri toplanıyor", systemImage: "chart.xyaxis.line",
                                       description: Text("Grafik birkaç dakika içinde dolacak."))
                    .frame(height: 140)
            } else if let window {
                chart.chartXScale(domain: Date().addingTimeInterval(-window)...Date()).frame(height: 140)
            } else {
                chart.frame(height: 140)
            }
        }
    }

    private var chart: some View {
        Chart {
            ForEach(points, id: \.date) { p in
                if area {
                    AreaMark(x: .value("Zaman", p.date), y: .value(title, p.value))
                        .foregroundStyle(color.opacity(0.18).gradient)
                        .interpolationMethod(.monotone)
                }
                LineMark(x: .value("Zaman", p.date), y: .value(title, p.value))
                    .foregroundStyle(color)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.monotone)
            }
            if let reference {
                RuleMark(y: .value(reference.label, reference.value))
                    .foregroundStyle(Color.secondary.opacity(0.6))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .annotation(position: .top, alignment: .leading) {
                        Text(reference.label).font(.subheadline).foregroundStyle(.secondary)
                    }
            }
            if let p = selectedPoint {
                RuleMark(x: .value("Seçili", p.date))
                    .foregroundStyle(Color.secondary.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                PointMark(x: .value("Zaman", p.date), y: .value(title, p.value))
                    .foregroundStyle(color)
                    .symbolSize(70)
            }
        }
        .chartXSelection(value: $selected)
        .chartYScale(domain: domain ?? autoDomain)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { value in
                AxisGridLine().foregroundStyle(Color.secondary.opacity(0.15))
                AxisValueLabel {
                    // Fixed size: a mark close to the trailing edge was cut to "…".
                    if let date = value.as(Date.self) {
                        Text(date, format: .dateTime.hour().minute()).fixedSize()
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { _ in
                AxisGridLine().foregroundStyle(Color.secondary.opacity(0.15))
                AxisValueLabel()
            }
        }
    }

    private var autoDomain: ClosedRange<Double> {
        let values = points.map(\.value)
        let lo = values.min() ?? 0, hi = values.max() ?? 1
        let pad = max((hi - lo) * 0.2, 1)
        return (lo - pad)...(hi + pad)
    }
}

/// The three history charts. Equatable on the sample list, so the live 5 s telemetry refresh of the
/// overview doesn't re-render (and re-measure) the charts; they update once a minute with new samples.
struct HistorySection: View, Equatable {
    let samples: [BatteryManager.Sample]
    let limit: Int

    static func == (a: Self, b: Self) -> Bool {
        a.limit == b.limit && a.samples.count == b.samples.count && a.samples.last?.date == b.samples.last?.date
    }

    /// At most ~240 points per chart; more is invisible at card width and costly to draw.
    private var points: [BatteryManager.Sample] {
        let step = max(1, samples.count / 240)
        guard step > 1 else { return samples }
        var out = stride(from: 0, to: samples.count, by: step).map { samples[$0] }
        if let last = samples.last, out.last?.date != last.date { out.append(last) }
        return out
    }

    var body: some View {
        let pts = points
        let last = samples.last
        CardGrid(stretchLastRow: false) {
            HistoryChart(
                title: String(localized: "Pil seviyesi"), headline: last.map { String(localized: "%\($0.percent)") } ?? "–", symbol: "battery.75percent",
                color: .green, samples: pts, value: { Double($0.percent) },
                format: { String(localized: "%\(Int($0))") }, domain: 0...100,
                reference: limit < 100 ? (Double(limit), String(localized: "Sınır %\(limit)")) : nil,
                area: true
            )
            HistoryChart(
                title: String(localized: "Pil sıcaklığı"),
                headline: last?.temperature.map { String(format: "%.1f °C", locale: .ui, $0) } ?? "–",
                symbol: "thermometer.medium", color: .orange, samples: pts,
                value: { $0.temperature }, format: { String(format: "%.1f °C", locale: .ui, $0) }
            )
            HistoryChart(
                title: String(localized: "Sistem güç tüketimi"), headline: last.map { String(format: "%.1f W", locale: .ui, $0.systemLoad) } ?? "–",
                symbol: "bolt", color: .purple, samples: pts,
                value: { $0.systemLoad }, format: { String(format: "%.1f W", locale: .ui, $0) }
            )
        }
    }
}
