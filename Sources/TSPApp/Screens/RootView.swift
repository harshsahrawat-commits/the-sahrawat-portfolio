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
            case .working(let what):
                LockScreen(starting: true, working: what)
            case .failed(let message):
                FailedView(message: message)
            case .ready:
                if app.locked { LockScreen(starting: false) } else { MainLayout() }
            }
        }
        .font(.body)
        .foregroundStyle(Color.ink)
        .tint(Color.ink)
        // While locked, no window can open over the lock screen, even if something asks for one.
        .sheet(item: app.locked ? .constant(nil) : $app.sheet) { sheet in
            Group {
                switch sheet {
                case .settings: SettingsView()
                case .history: HistoryView()
                case .password(let id): PasswordSheet(documentId: id)
                case .people: PeopleSheet()
                case .brief: BriefSheet()
                case .unsorted: UnsortedRowsSheet()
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
    var working: String? = nil

    var body: some View {
        VStack(spacing: 22) {
            Text("TSP").font(.tsp(26, 800)).foregroundStyle(Color.lime)
                .frame(width: 72, height: 72).background(RoundedRectangle(cornerRadius: 18).fill(Color.ink))
            Text("The Sahrawat Portfolio").font(.pageTitle)
            if starting {
                Chip(text: working ?? "Opening", icon: "clock")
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
    /// The right-hand "Needs you" tile slides in and out with the bell, which stays put at the far right of the top bar.
    @AppStorage("tsp.needsOpen") private var needsOpen = true

    var body: some View {
        GeometryReader { g in
            let wide = g.size.width >= 1260
            HStack(alignment: .top, spacing: 0) {
                NavRail()
                VStack(spacing: 0) {
                    if app.sampleMode {
                        SampleBanner().padding(.horizontal, 24).padding(.top, 16)
                    }
                    // The top bar runs the full width, above the panel too, so the bell is always at the far right.
                    // On the Your Chats screen the right-hand tile is hidden (you are already in a chat), so the bell
                    // opens "Needs you" as a popover, as in a narrow window.
                    let panelHere = wide && !app.chatScreen
                    TopBar(wide: panelHere, panelOpen: panelHere && needsOpen, showPanel: $showPanelPopover) {
                        needsOpen.toggle()
                    }
                        .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 14)
                    HStack(alignment: .top, spacing: 0) {
                        if app.chatScreen {
                            ChatScreen()
                                .padding(.horizontal, 24).padding(.bottom, 20).padding(.top, 4)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            ScrollView {
                                content
                                    .padding(.horizontal, 24).padding(.bottom, 32).padding(.top, 4)
                                    .frame(maxWidth: .infinity, alignment: .topLeading)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        // Opens and closes the way the left menu does: its width eases between 0 and 384 while the
                        // panel inside keeps its size, so it slides out from under the edge instead of jumping.
                        if panelHere {
                            SidePanel()
                                .frame(width: 360)
                                .padding(.top, 4).padding(.bottom, 16).padding(.trailing, 24)
                                .frame(width: needsOpen ? 384 : 0, alignment: .leading)
                                .clipped()
                                .allowsHitTesting(needsOpen)
                                .accessibilityHidden(!needsOpen)
                        }
                    }
                    .clipped()
                    .animation(.easeOut(duration: 0.18), value: needsOpen)
                }
                .frame(maxWidth: .infinity)
            }
            // Widening the window past the point where the panel fits closes the small popover, and the panel shows
            // instead, so "Needs you" never appears twice.
            .onChange(of: wide) { _, isWide in
                if isWide && showPanelPopover && !app.chatScreen { showPanelPopover = false; needsOpen = true }
            }
            // Leaving Your Chats in a wide window brings the panel back, so the popover closes.
            .onChange(of: app.chatScreen) { _, chats in
                if !chats && wide && showPanelPopover { showPanelPopover = false; needsOpen = true }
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
            case .watchlist: WatchlistView()
            case .memory: MemoryView()
            case .income: FlowView(direction: "in")
            case .spending: FlowView(direction: "out")
            case .upload: UploadView()
            }
        }
    }
}

/// Left menu. Wide: a bigger icon and the full name of each page. Folded: icons only, names on hover.
/// The choice is remembered. Control-Command-S folds and unfolds it, as in other Mac apps.
struct NavRail: View {
    @EnvironmentObject var app: AppState
    @AppStorage("tsp.navWide") private var wide = true
    @State private var hoveredNav: Screen?
    @State private var hoveredChats = false
    @State private var chatRows = 0

    var body: some View {
        VStack(alignment: wide ? .leading : .center, spacing: 0) {
            HStack(spacing: 10) {
                Text("TSP").font(.tsp(16, 800)).foregroundStyle(Color.lime)
                    .frame(width: 46, height: 46).background(RoundedRectangle(cornerRadius: 12).fill(Color.ink))
                if wide {
                    Spacer(minLength: 0)
                    toggle
                }
            }
            .padding(.top, 28).padding(.horizontal, wide ? 16 : 0)
            if !wide { toggle.padding(.top, 10) }
            ScrollViewReader { menu in
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 4) {
                        ForEach(Screen.allCases) { s in
                            item(s)
                            // "Your Chats" sits under Home, so it shows in any window, folded or not.
                            if s == .home { chatsItem }
                        }
                        YourChatsList(wide: wide, loaded: { rows in
                            // A chat added or removed while Your Chats is open keeps the list in view.
                            if rows != chatRows { chatRows = rows; if app.chatScreen { showChats(menu) } }
                        }, reveal: {
                            withAnimation(.easeOut(duration: 0.2)) { menu.scrollTo("chatsSearch", anchor: .top) }
                        }, shown: {
                            // The menu widened on Your Chats: the list is back, so bring it into view.
                            if app.chatScreen { showChats(menu) }
                        })
                        .id("chats")
                    }
                    .padding(.top, 14).padding(.bottom, 14).padding(.horizontal, wide ? 12 : 0)
                }
                // The chat list is below the pages, so opening Your Chats brings it into view.
                .onChange(of: app.chatScreen) { _, open in if open { showChats(menu) } }
            }
        }
        .frame(width: wide ? 212 : 88)
        .frame(maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .trailing) { Rectangle().fill(Color.ink).frame(width: 2) }
        .animation(.easeOut(duration: 0.18), value: wide)
    }

    func showChats(_ menu: ScrollViewProxy) {
        guard wide else { return }
        withAnimation(.easeOut(duration: 0.2)) { menu.scrollTo("chats", anchor: UnitPoint(x: 0.5, y: 0.25)) }
    }

    var toggle: some View {
        Button { wide.toggle() } label: {
            Icon(name: wide ? "chevLeft" : "chevRight", size: 16, weight: 2.4).frame(width: 22, height: 22)
        }
        .buttonStyle(.smallPlain)
        .keyboardShortcut("s", modifiers: [.command, .control])
        .help(wide ? "Fold the menu" : "Show the menu names")
        .accessibilityLabel(wide ? "Fold the menu" : "Show the menu names")
    }

    func item(_ s: Screen) -> some View {
        navRow(icon: s.icon, title: s.title, on: app.screen == s && !app.chatScreen, hovered: hoveredNav == s) {
            app.screen = s
            app.openProperty = nil
            app.chatScreen = false
        }
        .onHover { inside in hoveredNav = inside ? s : (hoveredNav == s ? nil : hoveredNav) }
        .animation(.easeOut(duration: 0.12), value: hoveredNav)
    }

    /// Opens the Your Chats screen, keeping the chat already open there.
    var chatsItem: some View {
        navRow(icon: "spark", title: "Your Chats", on: app.chatScreen, hovered: hoveredChats) {
            app.openChat(AppState.chatsModel.chat)
        }
        .onHover { hoveredChats = $0 }
        .animation(.easeOut(duration: 0.12), value: hoveredChats)
    }

    func navRow(icon: String, title: String, on: Bool, hovered: Bool, action: @escaping () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12)
        return Button(action: action) {
            HStack(spacing: 12) {
                Icon(name: icon, size: 22)
                    .frame(width: wide ? 26 : 50, height: 26)
                if wide {
                    Text(title).font(.tsp(15.5, on ? 800 : 650)).lineLimit(1).minimumScaleFactor(0.85)
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, wide ? 12 : 0).padding(.vertical, 9)
            .frame(width: wide ? nil : 64)
            .frame(maxWidth: wide ? .infinity : nil, alignment: .leading)
            .background(shape.fill(on ? Color.lime : Color.clear)
                .background(shape.fill(on ? Color.ink : .clear).offset(x: 2, y: 2)))
            .overlay(shape.strokeBorder(on ? Color.ink : .clear, lineWidth: 2))
            .background(shape.fill(Color.track).opacity(hovered && !on ? 1 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .help(wide ? "" : title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Shown across the top while the made-up family is loaded, so sample figures are never mistaken for real ones.
struct SampleBanner: View {
    @EnvironmentObject var app: AppState
    @State private var confirming = false

    var body: some View {
        HStack(spacing: 12) {
            Chip(text: "SAMPLE", fill: .ink, textColor: .lime, icon: "eye")
            Text("This is a made-up family. Nothing here is real.").font(.bodyStrong)
            Spacer()
            Button("Remove sample data") { confirming = true }.buttonStyle(.smallPlain)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .modifier(HardShadow(radius: 14, offset: 3, fill: .lime))
        .confirmationDialog("Remove the sample data?", isPresented: $confirming) {
            Button("Remove sample data", role: .destructive) { Task { await app.removeSample() } }
            Button("Keep it", role: .cancel) {}
        } message: {
            Text("The made-up family and its files are deleted. Your own data is not touched.")
        }
    }
}

struct TopBar: View {
    @EnvironmentObject var app: AppState
    let wide: Bool
    let panelOpen: Bool
    @Binding var showPanel: Bool
    let openPanel: () -> Void

    /// How much the top bar shows: everything, then without the date and the word "Upload", then only the chosen
    /// person's name. The widest that fits wins, so nothing in it wraps or breaks a word.
    enum Fit { case full, compact, tight }

    var body: some View {
        HStack(spacing: 12) {
            ViewThatFits(in: .horizontal) {
                bar(.full)
                bar(.compact)
                bar(.tight)
            }
            // Always here, at the far right: it shows or hides "Needs you" and stays lit while the panel is open.
            // Kept out of the layouts above so there is only ever one popover.
            IconButton(icon: "bell", label: panelOpen || showPanel ? "Hide Needs you" : "Show Needs you", badge: app.needs.count,
                       active: panelOpen || showPanel) {
                // The bell always opens on "Needs you", whichever tab was used last.
                if !(panelOpen || showPanel) { UserDefaults.standard.set("needs", forKey: "tsp.sideTab") }
                if wide { openPanel() } else { showPanel.toggle() }
            }
            .popover(isPresented: $showPanel, arrowEdge: .bottom) {
                SidePanel().frame(width: 360, height: 560).padding(10).environmentObject(app)
            }
        }
    }

    func bar(_ fit: Fit) -> some View {
        HStack(spacing: 12) {
            if fit == .full {
                HStack(spacing: 6) {
                    Icon(name: "cal", size: 15)
                    Text(Dates.dayLabel()).font(.tsp(13, 700)).lineLimit(1).fixedSize()
                }
                .padding(.horizontal, 11).padding(.vertical, 5)
                .overlay(Capsule().strokeBorder(Color.ink, lineWidth: 2))
            }
            if let busy = app.busy {
                if fit == .tight { Icon(name: "refresh", size: 16).help(busy).accessibilityLabel(busy) }
                else { Chip(text: busy, fill: .lime, icon: "refresh").fixedSize() }
            }
            Spacer(minLength: 0)
            if !app.people.isEmpty { PersonSwitch(namesOnlyWhenChosen: fit == .tight) }
            IconButton(icon: "hist", label: "History: undo any change") { app.sheet = .history }
            IconButton(icon: "gear", label: "Settings") { app.sheet = .settings }
            Button { app.screen = .upload; app.openProperty = nil } label: {
                HStack(spacing: 8) {
                    Icon(name: "up", size: 18, weight: 2.4)
                    if fit == .full { Text("Upload").lineLimit(1).fixedSize() }
                }
            }
            .buttonStyle(.primary)
            .help("Upload")
            .accessibilityLabel("Upload")
        }
    }
}
