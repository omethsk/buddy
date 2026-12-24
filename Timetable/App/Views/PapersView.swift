import Charts
import SwiftUI

/// Past paper scores: a line per subject, weak topics, and the full list.
struct PapersView: View {
    @Environment(ScheduleStore.self) private var store

    var body: some View {
        let scores = store.papers.scores.sorted { $0.day < $1.day }
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Past papers").font(.buddy(32))
                if scores.isEmpty {
                    Text("Tell Buddy your results, e.g. “physics 2023 paper 2, 68%, weak on waves and optics”, and they'll show up here.")
                        .foregroundStyle(.secondary)
                } else {
                    Chart(scores) { s in
                        LineMark(x: .value("Date", PlannerDay.date(s.day) ?? .now), y: .value("Score", s.percent))
                            .foregroundStyle(by: .value("Subject", s.subject))
                            .symbol(by: .value("Subject", s.subject))
                    }
                    .chartYScale(domain: 0...100)
                    .frame(height: 240)

                    ForEach(PaperStats.summary(scores), id: \.subject) { r in
                        HStack(alignment: .firstTextBaseline) {
                            Text(r.subject).font(.buddy(15))
                            Text("avg \(Int(r.average))%").foregroundStyle(.secondary)
                            Text("\(r.trend >= 0 ? "▲" : "▼") \(Int(abs(r.trend)))").foregroundStyle(r.trend >= 0 ? .green : .red)
                            Spacer()
                            if !r.weak.isEmpty { Text("Weak: " + r.weak.joined(separator: ", ")).font(.buddy(15)).foregroundStyle(PlannerStyle.warn) }
                        }
                    }
                    Divider()
                    ForEach(scores.reversed()) { s in
                        HStack {
                            Text(s.day).monospacedDigit().foregroundStyle(.secondary)
                            Text("\(s.subject) · \(s.paper)")
                            Spacer()
                            Text("\(Int(s.percent))%").monospacedDigit().bold()
                            Button { store.papers.delete(s.id) } label: { Image(systemName: "trash") }
                                .buttonStyle(.plain).foregroundStyle(.secondary).help("Delete")
                        }
                    }
                }
            }
            .padding(24)
        }
    }
}
