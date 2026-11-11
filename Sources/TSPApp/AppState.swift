import SwiftUI
import LocalAuthentication
import TSPCore

enum Screen: String, CaseIterable, Identifiable {
    case home, holdings, stocks, funds, banks, deposits, ppf, metals, insurance, properties, loans, income, spending, upload
    var id: String { rawValue }

    /// One word under the icon in the side menu.
    var navLabel: String {
        switch self {
        case .home: "Home"; case .holdings: "Holdings"; case .stocks: "Stocks"; case .funds: "Funds"
        case .banks: "Banks"; case .deposits: "FDs"; case .ppf: "PPF"; case .metals: "Gold"
        case .insurance: "Insurance"; case .properties: "Property"; case .loans: "Loans"; case .income: "Income"
        case .spending: "Spending"; case .upload: "Upload"
        }
    }

    /// Full page title.
    var title: String {
        switch self {
        case .home: "Home"; case .holdings: "Holdings"; case .stocks: "Stocks"; case .funds: "Mutual funds"
        case .banks: "Bank accounts"; case .deposits: "Fixed deposits"; case .ppf: "PPF"; case .metals: "Gold and silver"
        case .insurance: "Insurance"; case .properties: "Properties"; case .loans: "Loans"; case .income: "Income"
        case .spending: "Spending"; case .upload: "Upload"
        }
    }

    var icon: String {
        switch self {
        case .home: "home"; case .holdings: "hold"; case .stocks: "chartUp"; case .funds: "funds"; case .banks: "bank"
        case .deposits: "fd"; case .ppf: "ppf"; case .metals: "gold"; case .insurance: "shield"; case .properties: "prop"
        case .loans: "loan"; case .income: "moneyIn"; case .spending: "moneyOut"; case .upload: "up"
        }
    }
}

@MainActor
final class AppState: ObservableObject {
    enum Phase: Equatable { case starting, ready, failed(String) }

    let engine: Engine = {
        #if DEBUG
        // Debug builds only: a separate data folder with made-up data, for trying the app and screenshots.
        if let dir = ProcessInfo.processInfo.environment["TSP_DATA_DIR"] {
            return Engine(paths: AppPaths(root: URL(fileURLWithPath: dir, isDirectory: true)))
        }
        #endif
        return Engine()
    }()
    @Published var phase: Phase = .starting
    @Published var locked = true
    @Published var unlockMessage: String?
    @Published var people: [Person] = []
    @Published var person: Int? = nil { didSet { if oldValue != person { bump() } } }
    @Published var screen: Screen = .home
    @Published var needs: [NeedsYou] = []
    @Published var refresh = 0
    @Published var busy: String?
    @Published var toast: String?
    @Published var sheet: Sheet?
    @Published var openProperty: Int?
    @Published var openMailbox: Int?

    enum Sheet: Identifiable {
        case settings, history, password(Int), people
        var id: String {
            switch self { case .settings: "settings"; case .history: "history"; case .password(let i): "pw\(i)"; case .people: "people" }
        }
    }

    private var lastActive = Date()
    private var dailyTimer: Timer?

    var store: Store { engine.store }

    func start() async {
        do {
            try await engine.start()
            #if DEBUG
            if ProcessInfo.processInfo.environment["TSP_DEMO"] == "1" {
                try await DemoData.seed(engine)
                locked = false
            }
            #endif
            phase = .ready
            await reloadPeople()
            await reloadNeeds()
        } catch {
            phase = .failed(error.localizedDescription)
        }
        observeLocking()
    }

    func label(for personId: Int?) -> String {
        people.first { $0.id == personId }?.label ?? "Everyone"
    }

    // MARK: Lock

    /// Touch ID when the lid is open; the Mac password otherwise. macOS chooses.
    func unlock() {
        #if DEBUG
        if ProcessInfo.processInfo.environment["TSP_DEMO"] == "1" { locked = false; return }
        #endif
        let context = LAContext()
        context.localizedCancelTitle = "Not now"
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            unlockMessage = "This Mac has no password set, so the app can't be locked."
            locked = false
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "open The Sahrawat Portfolio") { ok, _ in
            Task { @MainActor in
                if ok {
                    self.locked = false
                    self.unlockMessage = nil
                    self.lastActive = Date()
                    self.startDailyWork()
                } else {
                    self.unlockMessage = "Not unlocked."
                }
            }
        }
    }

    func lock() { locked = true }

    private func observeLocking() {
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in Task { @MainActor in self?.lock() } }
        }
        let nc = NotificationCenter.default
        nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.lastActive = Date() }
        }
        nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if Date().timeIntervalSince(self.lastActive) > 10 * 60 { self.lock() }
            }
        }
    }

    // MARK: Data

    func bump() { refresh += 1 }

    func reloadPeople() async {
        people = (try? await store.people()) ?? []
        if people.isEmpty { sheet = .people }
    }

    func reloadNeeds() async {
        needs = await engine.needsYou()
    }

    func afterChange(_ message: String? = nil) async {
        bump()
        await reloadNeeds()
        if let message { show(message) }
    }

    func show(_ message: String) {
        toast = message
        let current = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            if self?.toast == current { self?.toast = nil }
        }
    }

    func startDailyWork() {
        guard dailyTimer == nil else { return }
        Task { await runDaily(force: false) }
        dailyTimer = Timer.scheduledTimer(withTimeInterval: 30 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.runDaily(force: false) }
        }
    }

    func runDaily(force: Bool) async {
        guard phase == .ready, busy == nil else { return }
        busy = force ? "Checking prices and mail" : nil
        let result = await engine.runDaily(force: force)
        busy = nil
        if let result {
            var bits: [String] = []
            if let p = result.prices, p.funds + p.stocks > 0 { bits.append("\(p.funds + p.stocks) prices updated") }
            if let m = result.mail, m.documents > 0 { bits.append("\(m.documents) new from mail") }
            await afterChange(bits.isEmpty ? (force ? "Everything is up to date" : nil) : bits.joined(separator: " · "))
        }
    }

    /// Runs a write and refreshes, showing any error plainly.
    func perform(_ label: String? = nil, _ work: @escaping () async throws -> Void) {
        Task {
            do {
                try await work()
                await afterChange(label)
            } catch {
                show(error.localizedDescription)
            }
        }
    }
}
