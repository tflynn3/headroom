import Charts
import HeadroomCore
import SwiftUI

private func gigabytes(_ bytes: Int64) -> Double { Double(bytes) / 1e9 }

private struct Tooltip<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 3) { content }
            .font(.callout)
            .padding(8)
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.15)))
    }
}

/// Data on disk today, stacked by the week it arrived.
struct ArrivalChart: View {
    var weeks: [WeekBucket]
    @State private var hovered: String?
    @State private var showsTable = false

    private struct Column: Identifiable {
        var week: String
        var values: [Series: Double]
        var total: Double { values.values.reduce(0, +) }
        var id: String { week }
    }

    private struct Slice: Identifiable {
        var week: String
        var series: Series
        var low: Double
        var high: Double
        var id: String { "\(week)-\(series.rawValue)" }
    }

    private var columns: [Column] {
        weeks.suffix(16).map { week in
            var values: [Series: Double] = [:]
            for (key, bytes) in week.bytes {
                values[Series(key), default: 0] += gigabytes(bytes)
            }
            return Column(week: Format.day(week.start), values: values)
        }
    }

    private var slices: [Slice] {
        let tallest = columns.map(\.total).max() ?? 1
        // A 2-point gap in the surface colour between stacked parts.
        let gap = tallest * 2 / 200
        return columns.flatMap { column -> [Slice] in
            var base = 0.0
            return Series.allCases.compactMap { series in
                guard let value = column.values[series], value > 0 else { return nil }
                defer { base += value }
                let low = base > 0 && value > gap ? base + gap : base
                return Slice(week: column.week, series: series, low: low, high: base + value)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Chart {
                ForEach(slices) { slice in
                    BarMark(x: .value("Week", slice.week),
                            yStart: .value("From", slice.low), yEnd: .value("GB", slice.high),
                            width: .fixed(22))
                        .foregroundStyle(by: .value("Kind", slice.series.label))
                        .cornerRadius(2)
                }
                if let hovered, let column = columns.first(where: { $0.week == hovered }) {
                    RuleMark(x: .value("Week", column.week))
                        .foregroundStyle(Color.primary.opacity(0.25))
                        .annotation(position: .top, spacing: 0,
                                    overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                            tooltip(column)
                        }
                }
            }
            .chartForegroundStyleScale(domain: Series.allCases.map(\.label), range: Series.allCases.map(\.color))
            .chartLegend(position: .top, alignment: .leading)
            .chartXScale(domain: columns.map(\.week))
            .chartXAxis { AxisMarks { _ in AxisValueLabel() } }
            .chartYAxis {
                AxisMarks(position: .leading) { value in
                    AxisGridLine()
                    AxisValueLabel { if let v = value.as(Double.self) { Text("\(Int(v)) GB") } }
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onContinuousHover { phase in
                            guard case .active(let point) = phase, let frame = proxy.plotFrame else {
                                hovered = nil
                                return
                            }
                            hovered = proxy.value(atX: point.x - geometry[frame].origin.x, as: String.self)
                        }
                }
            }
            .frame(height: 230)

            Text("Counts what is on disk now, by the week it arrived. A VM disk or log counts from the day it was created, though it may have grown since.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            DisclosureGroup("Show as a table", isExpanded: $showsTable) { table.padding(.top, 6) }
                .font(.callout)
        }
    }

    private func tooltip(_ column: Column) -> some View {
        Tooltip {
            Text("Week of \(column.week)").fontWeight(.semibold)
            ForEach(Series.allCases.filter { (column.values[$0] ?? 0) >= 0.05 }, id: \.self) { series in
                HStack(spacing: 6) {
                    Capsule().fill(series.color).frame(width: 12, height: 3)
                    Text(String(format: "%.1f GB", column.values[series] ?? 0)).fontWeight(.medium).monospacedDigit()
                    Text(series.label).foregroundStyle(.secondary)
                }
            }
            Text(String(format: "%.1f GB in all", column.total)).foregroundStyle(.secondary)
        }
    }

    private var table: some View {
        Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 4) {
            GridRow {
                Text("Week of").gridColumnAlignment(.leading)
                ForEach(Series.allCases, id: \.self) { Text($0.label) }
                Text("All")
            }
            .foregroundStyle(.secondary)
            Divider()
            ForEach(columns) { column in
                GridRow {
                    Text(column.week)
                    ForEach(Series.allCases, id: \.self) { series in
                        Text((column.values[series] ?? 0) >= 0.05 ? String(format: "%.1f", column.values[series]!) : "–")
                    }
                    Text(String(format: "%.1f", column.total)).fontWeight(.medium)
                }
                .monospacedDigit()
            }
        }
        .font(.callout)
    }
}

struct FreeSpaceChart: View {
    var history: [Snapshot]
    var threshold: Int64
    var total: Int64
    @State private var hovered: Snapshot?

    private var span: TimeInterval {
        guard let first = history.first, let last = history.last else { return 0 }
        return last.date.timeIntervalSince(first.date)
    }

    var body: some View {
        if history.count < 2 {
            Text("This fills in as Headroom scans and samples free space. Leave it in the menu bar to collect points.")
                .foregroundStyle(.secondary)
        } else {
            Chart {
                ForEach(history) { point in
                    LineMark(x: .value("Time", point.date), y: .value("Free GB", gigabytes(point.free)))
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                        .foregroundStyle(Series.workspaces.color)
                }
                if let last = history.last {
                    PointMark(x: .value("Time", last.date), y: .value("Free GB", gigabytes(last.free)))
                        .foregroundStyle(Series.workspaces.color)
                        .symbolSize(60)
                        .annotation(position: .top, alignment: .trailing) {
                            Text(Format.bytes(last.free)).font(.caption).foregroundStyle(.secondary)
                        }
                }
                RuleMark(y: .value("Warning", gigabytes(threshold)))
                    .foregroundStyle(Insight.Level.critical.tint)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .annotation(position: .bottom, alignment: .leading) {
                        Text("Warns below \(Format.bytes(threshold))").font(.caption).foregroundStyle(.secondary)
                    }
                if let hovered {
                    RuleMark(x: .value("Time", hovered.date))
                        .foregroundStyle(Color.primary.opacity(0.25))
                        .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                            Tooltip {
                                Text(Format.bytes(hovered.free) + " free").fontWeight(.semibold)
                                Text(hovered.date.formatted(date: .abbreviated, time: .shortened))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    PointMark(x: .value("Time", hovered.date), y: .value("Free GB", gigabytes(hovered.free)))
                        .foregroundStyle(Series.workspaces.color)
                        .symbolSize(70)
                }
            }
            .chartYScale(domain: 0...max(gigabytes(total), 1))
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 5)) { _ in
                    AxisValueLabel(format: span < 3 * 86_400 ? .dateTime.weekday(.abbreviated).hour()
                                                             : .dateTime.month(.abbreviated).day())
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading) { value in
                    AxisGridLine()
                    AxisValueLabel { if let v = value.as(Double.self) { Text("\(Int(v)) GB") } }
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onContinuousHover { phase in
                            guard case .active(let location) = phase, let frame = proxy.plotFrame,
                                  let date: Date = proxy.value(atX: location.x - geometry[frame].origin.x) else {
                                hovered = nil
                                return
                            }
                            hovered = history.min {
                                abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date))
                            }
                        }
                }
            }
            .frame(height: 180)
        }
    }
}
