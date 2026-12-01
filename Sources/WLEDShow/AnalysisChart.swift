import Charts
import ShowCore
import SwiftUI

struct HistoryPoint: Identifiable {
    let id: Int
    let t: Double
    let level: Float
    let bpm: Double
    let section: ShowCore.Section
}

extension ShowCore.Section {
    var color: Color {
        switch self {
        case .drop: .red
        case .buildup: .orange
        case .chorus: .pink
        case .verse: .cyan
        case .breakdown, .intro: .purple
        case .silence: .gray
        }
    }
}

/// Last ~2 minutes of analysis: energy, BPM (scaled /200) and a section band underneath.
struct AnalysisChart: View {
    let history: [HistoryPoint]

    private var points: [HistoryPoint] {
        let step = max(1, history.count / 600)
        return stride(from: 0, to: history.count, by: step).map { history[$0] }
    }

    private func sectionMark(_ p: HistoryPoint, now: Double, dt: Double) -> some ChartContent {
        RectangleMark(xStart: .value("t", p.t - now), xEnd: .value("t", p.t - now + dt),
                      yStart: .value("v", -0.12), yEnd: .value("v", -0.02))
            .foregroundStyle(p.section.color)
    }

    private func levelMark(_ p: HistoryPoint, now: Double) -> some ChartContent {
        LineMark(x: .value("t", p.t - now), y: .value("v", Double(p.level)), series: .value("s", "Énergie"))
            .foregroundStyle(Color.white)
    }

    private func bpmMark(_ p: HistoryPoint, now: Double) -> some ChartContent {
        LineMark(x: .value("t", p.t - now), y: .value("v", min(1, p.bpm / 200)), series: .value("s", "BPM"))
            .foregroundStyle(Color.yellow)
            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
    }

    var body: some View {
        let pts = points
        let now = history.last?.t ?? 0
        let dt = pts.count > 1 ? (pts[pts.count - 1].t - pts[0].t) / Double(pts.count - 1) : 0.1
        VStack(alignment: .leading, spacing: 8) {
            Chart {
                ForEach(pts) { p in sectionMark(p, now: now, dt: dt) }
                ForEach(pts) { p in levelMark(p, now: now) }
                ForEach(pts) { p in bpmMark(p, now: now) }
            }
            .chartYScale(domain: -0.12...1)
            .chartXAxisLabel("secondes")
            .chartYAxis {
                AxisMarks(position: .leading, values: [0, 0.5, 1]) { AxisValueLabel("\(Int(($0.as(Double.self) ?? 0) * 100)) %") }
                AxisMarks(position: .trailing, values: [0, 0.5, 1]) { AxisValueLabel("\(Int(($0.as(Double.self) ?? 0) * 200)) BPM") }
            }
            HStack(spacing: 12) {
                Label("Énergie", systemImage: "line.diagonal").foregroundStyle(.white)
                Label("BPM", systemImage: "line.diagonal").foregroundStyle(.yellow)
                ForEach([ShowCore.Section.intro, .verse, .chorus, .buildup, .drop, .silence], id: \.self) { s in
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 2).fill(s.color).frame(width: 10, height: 10)
                        Text(s == .intro ? "Intro / Break" : s.rawValue)
                    }
                }
            }
            .font(.caption)
        }
    }
}
