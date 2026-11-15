import SwiftUI
import TSPCore

/// What the assistant has cost this month, with its two guards (the AI agent build plan, section 7), in Settings under
/// Claude. Harsh changes the monthly guard here; the count starts again on the 1st.
struct SpendingMeter: View {
    @EnvironmentObject var app: AppState
    @State private var meter: Spending.Meter?
    @State private var limit = ""
    /// The saved limit last put in the box, so a reload doesn't throw away what Harsh is typing.
    @State private var shownMonthly: Double?
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What the assistant costs").font(.bodyStrong)
            if let m = meter {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(Money.dollars(m.spent)).font(.tsp(22, 800))
                    Text("of \(Money.dollars(m.limit, cents: false)) this month").font(.small).foregroundStyle(Color.muted)
                    Spacer()
                    if m.paused {
                        Text(m.monthReached ? "Paused for the month" : "Paused for today").font(.tsp(12.5, 800))
                            .padding(.horizontal, 8).padding(.vertical, 3).outlined(8, fill: .coral)
                    }
                }
                GeometryReader { g in
                    let share = m.limit > 0 ? min(max(m.spent / m.limit, 0), 1) : 1
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 6).fill(Color.track)
                        RoundedRectangle(cornerRadius: 6).fill(m.monthReached ? Color.coral : Color.lime).frame(width: g.size.width * share)
                    }
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.ink, lineWidth: 2))
                }
                .frame(height: 14)
                .accessibilityLabel("\(Money.dollars(m.spent)) of \(Money.dollars(m.limit, cents: false)) used this month")
                VStack(alignment: .leading, spacing: 4) {
                    line("Questions", m.questions)
                    line("\"Think harder\"", m.thinkHarder)
                    line("Daily runs", m.dailyRuns)
                    line("Today", m.today, note: "a day past \(Money.dollars(Spending.dayLimit, cents: false)) pauses it")
                }
                Text("Reading statements and emails this month: \(Money.dollars(m.reading)). It has its own weekly plan and never pauses the assistant.")
                    .font(.small).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Text("Monthly limit  $").font(.small)
                    TextField("15", text: $limit).textFieldStyle(.plain).font(.tsp(13, 700))
                        .padding(.horizontal, 8).padding(.vertical, 5).outlined(8).frame(width: 80)
                        .onSubmit(save)
                    Button("Save", action: save).buttonStyle(.smallPlain)
                        .disabled(Double(limit.trimmingCharacters(in: .whitespaces)) == m.monthly)
                    if m.extra > 0 { Text("+ \(Money.dollars(m.extra, cents: false)) allowed this month").font(.small) }
                }
                Text("It starts at $15: a safe start, not your budget, so change it any time. At three quarters a card in Needs you says what is left. When the limit is reached the assistant pauses until you allow $10 more this month. A day past \(Money.dollars(Spending.dayLimit, cents: false)) pauses it until you say carry on. The count starts again on the 1st.")
                    .font(.small).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
                let thisMonth = m.log.filter { $0.at.hasPrefix(m.month) }
                if !thisMonth.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("This month you").font(.small)
                        ForEach(Array(thisMonth.prefix(6).enumerated()), id: \.offset) { _, e in
                            Text("· \(words(e)), \(Dates.short(String(e.at.prefix(10)))) \(e.at.dropFirst(11))").font(.small)
                        }
                    }
                }
            }
            if let problem { Text(problem).font(.small).padding(8).outlined(10, fill: .coral) }
        }
        .padding(12).outlined(12)
        .task(id: app.refresh) { await load() }
    }

    func line(_ label: String, _ dollars: Double, note: String? = nil) -> some View {
        HStack(spacing: 6) {
            Text(label).font(.small).frame(width: 110, alignment: .leading)
            Text(Money.dollars(dollars)).font(.tsp(12.5, 800))
            if let note { Text("(\(note))").font(.small).foregroundStyle(Color.muted) }
        }
    }

    func words(_ e: Spending.LogEntry) -> String {
        switch e.what {
        case "more": return "allowed \(Money.dollars(e.dollars ?? Spending.extraStep, cents: false)) more"
        case "day": return "said carry on for the day"
        default: return "set the limit to \(Money.dollars(e.dollars ?? 0, cents: false))"
        }
    }

    func load() async {
        meter = try? await Spending(db: app.engine.db).meter()
        guard let m = meter else { return }
        let typed = limit.trimmingCharacters(in: .whitespaces)
        if shownMonthly == nil || Double(typed) == shownMonthly || typed.isEmpty { limit = String(Int(m.monthly)) }   // 1 to 1,000, whole dollars
        shownMonthly = m.monthly
    }

    func save() {
        problem = nil
        guard let dollars = Double(limit.trimmingCharacters(in: .whitespaces)), Spending.monthlyRange.contains(dollars) else {
            problem = Spending.SpendingError.badLimit.localizedDescription
            return
        }
        app.perform("Monthly limit set to \(Money.dollars(dollars, cents: false))") { try await Spending(db: app.engine.db).setMonthly(dollars) }
    }
}
