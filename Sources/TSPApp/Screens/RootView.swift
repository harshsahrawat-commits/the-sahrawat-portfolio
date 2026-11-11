import SwiftUI
import TSPCore

struct RootView: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        ZStack {
            Color.paper.ignoresSafeArea()
            switch app.phase {
            case .starting:
                LockScreen(starting: true)
            case .failed(let message):
                FailedView(message: message)
            case .ready:
                if app.locked { LockScreen(starting: false) } else { MainLayout() }
            }
        }
        .font(.body)
        .foregroundStyle(Color.ink)
        .tint(Color.ink)
        .sheet(item: $app.sheet) { sheet in
            Group {
                switch sheet {
                case .settings: SettingsView()
                case .history: HistoryView()
                case .password(let id): PasswordSheet(documentId: id)
                case .people: PeopleSheet()
                }
            }
            .environmentObject(app)
            .preferredColorScheme(.light)
        }
    }
}

struct LockScreen: View {
    @EnvironmentObject var app: AppState
    let starting: Bool

    var body: some View {
        VStack(spacing: 22) {
            Text("TSP").font(.tsp(26, 800)).foregroundStyle(Color.lime)
                .frame(width: 72, height: 72).background(RoundedRectangle(cornerRadius: 18).fill(Color.ink))
            Text("The Sahrawat Portfolio").font(.pageTitle)
            if starting {
                Chip(text: "Opening", icon: "clock")
            } else {
                Button { app.unlock() } label: {
                    HStack(spacing: 8) { Icon(name: "lock", size: 18); Text("Unlock") }
                }
                .buttonStyle(.primary)
                .keyboardShortcut(.defaultAction)
                if let msg = app.unlockMessage { Text(msg).font(.small).foregroundStyle(Color.muted) }
            }
        }
        .padding(48)
        .tile()
        .frame(width: 420)
    }
}

struct FailedView: View {
    let message: String
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) { AlertBadge(); Text("TSP couldn't start").font(.tsp(20, 800)) }
            Text(message).font(.body)
            Text("If PostgreSQL is missing, run this in Terminal, then open TSP again:").font(.small).foregroundStyle(Color.muted)
            Text("brew install postgresql@18").font(.system(.body, design: .monospaced)).textSelection(.enabled)
                .padding(10).outlined(10)
        }
        .tile()
        .frame(width: 520)
    }
}

struct MainLayout: View {
    @EnvironmentObject var app: AppState
    @State private var showPanelPopover = false

    var body: some View {
        GeometryReader { g in
            let wide = g.size.width >= 1260
            HStack(alignment: .top, spacing: 0) {
                NavRail()
                VStack(spacing: 0) {
                    TopBar(wide: wide, showPanel: $showPanelPopover)
                        .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 14)
                    ScrollView {
                        content
                            .padding(.horizontal, 24).padding(.bottom, 32).padding(.top, 4)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                }
                .frame(maxWidth: .infinity)
                if wide {
                    NeedsYouPanel()
                        .frame(width: 360)
                        .padding(.vertical, 16).padding(.trailing, 16)
                }
            }
        }
        .overlay(alignment: .bottom) {
            if let toast = app.toast {
                Text(toast).font(.tsp(14, 700)).foregroundStyle(Color.paper)
                    .padding(.horizontal, 18).padding(.vertical, 10)
                    .background(Capsule().fill(Color.ink))
                    .padding(.bottom, 24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .onTapGesture { app.toast = nil }
            }
        }
        .animation(.easeOut(duration: 0.2), value: app.toast)
    }

    @ViewBuilder var content: some View {
        if let id = app.openProperty, app.screen == .properties {
            PropertyDetailView(propertyId: id)
        } else {
            switch app.screen {
            case .home: HomeView()
            case .holdings: HoldingsView()
            case .stocks: StocksView()
            case .funds: FundsView()
            case .banks: BanksView()
            case .deposits: DepositsView()
            case .ppf: PPFView()
            case .metals: MetalsView()
            case .insurance: InsuranceView()
            case .properties: PropertiesView()
            case .loans: LoansView()
            case .income: FlowView(direction: "in")
            case .spending: FlowView(direction: "out")
            case .upload: UploadView()
            }
        }
    }
}

/// Left menu: 92px, icon plus one word. Scrolls when the window is short.
struct NavRail: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        VStack(spacing: 0) {
            Text("TSP").font(.tsp(15, 800)).foregroundStyle(Color.lime)
                .frame(width: 44, height: 44).background(RoundedRectangle(cornerRadius: 12).fill(Color.ink))
                .padding(.top, 30).padding(.bottom, 12)
            ScrollView(showsIndicators: false) {
                VStack(spacing: 4) {
                    ForEach(Screen.allCases) { s in item(s) }
                }
                .padding(.bottom, 12)
            }
            VStack(spacing: 4) {
                railButton("hist", "History") { app.sheet = .history }
                railButton("gear", "Settings") { app.sheet = .settings }
            }
            .padding(.bottom, 14)
        }
        .frame(width: 92)
        .overlay(alignment: .trailing) { Rectangle().fill(Color.ink).frame(width: 2) }
    }

    func item(_ s: Screen) -> some View {
        let on = app.screen == s
        return Button {
            app.screen = s
            app.openProperty = nil
        } label: {
            VStack(spacing: 3) {
                Icon(name: s.icon, size: 19)
                    .frame(width: 42, height: 34)
                    .background(RoundedRectangle(cornerRadius: 11).fill(on ? Color.lime : Color.clear)
                        .background(RoundedRectangle(cornerRadius: 11).fill(on ? Color.ink : .clear).offset(x: 2, y: 2)))
                    .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(on ? Color.ink : .clear, lineWidth: 2))
                Text(s.navLabel).font(.tsp(11.5, on ? 800 : 600)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(width: 80)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(s.title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    func railButton(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Icon(name: icon, size: 18).frame(width: 42, height: 30)
                Text(label).font(.tsp(11, 600))
            }
            .frame(width: 80).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct TopBar: View {
    @EnvironmentObject var app: AppState
    let wide: Bool
    @Binding var showPanel: Bool

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Icon(name: "cal", size: 15)
                Text(Dates.dayLabel()).font(.tsp(13, 700))
            }
            .padding(.horizontal, 11).padding(.vertical, 5)
            .overlay(Capsule().strokeBorder(Color.ink, lineWidth: 2))
            if let busy = app.busy { Chip(text: busy, fill: .lime, icon: "refresh") }
            Spacer()
            if !app.people.isEmpty { PersonSwitch() }
            if !wide {
                IconButton(icon: "bell", label: "Needs you", badge: app.needs.count) { showPanel.toggle() }
                    .popover(isPresented: $showPanel) { NeedsYouPanel().frame(width: 360, height: 560).padding(10).environmentObject(app) }
            }
            Button { app.screen = .upload; app.openProperty = nil } label: {
                HStack(spacing: 8) { Icon(name: "up", size: 18, weight: 2.4); Text("Upload") }
            }
            .buttonStyle(.primary)
        }
    }
}
