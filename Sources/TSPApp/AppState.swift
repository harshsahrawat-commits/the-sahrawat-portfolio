import SwiftUI
import LocalAuthentication
import TSPCore

enum Screen: String, CaseIterable, Identifiable {
    case home, holdings, stocks, funds, banks, deposits, ppf, metals, insurance, properties, loans, watchlist, memory, income, spending, upload
    var id: String { rawValue }

    /// One word under the icon in the side menu.
    var navLabel: String {
        switch self {
        case .home: "Home"; case .holdings: "Holdings"; case .stocks: "Stocks"; case .funds: "Funds"
        case .banks: "Banks"; case .deposits: "FDs"; case .ppf: "PPF"; case .metals: "Gold"
        case .insurance: "Insurance"; case .properties: "Property"; case .loans: "Loans"; case .watchlist: "Watch"; case .memory: "Memory"; case .income: "Income"
        case .spending: "Spending"; case .upload: "Upload"
        }
    }

    /// Full page title.
    var title: String {
        switch self {
        case .home: "Home"; case .holdings: "Holdings"; case .stocks: "Stocks"; case .funds: "Mutual funds"
        case .banks: "Bank accounts"; case .deposits: "Fixed deposits"; case .ppf: "PPF"; case .metals: "Gold and silver"
        case .insurance: "Insurance"; case .properties: "Properties"; case .loans: "Loans"; case .watchlist: "Watchlist"; case .memory: "Memory"; case .income: "Income"
        case .spending: "Spending"; case .upload: "Upload"
        }
    }

    var icon: String {
        switch self {
        case .home: "home"; case .holdings: "hold"; case .stocks: "chartUp"; case .funds: "funds"; case .banks: "bank"
        case .deposits: "fd"; case .ppf: "ppf"; case .metals: "gold"; case .insurance: "shield"; case .properties: "prop"
        case .loans: "loan"; case .watchlist: "eye"; case .memory: "file"; case .income: "moneyIn"; case .spending: "moneyOut"; case .upload: "up"
        }
    }
}

@MainActor
final class AppState: ObservableObject {
    enum Phase: Equatable { case starting, working(String), ready, failed(String) }

    /// Debug builds only: a throwaway data folder (TSP_DATA_DIR, never the real one) for trying the app on made-up
    /// data and for screenshots. Such a run uses an in-memory keychain and may skip the lock; nothing else may.
    static let throwaway: AppPaths? = {
        #if DEBUG
        return ThrowawayRun.dataFolder(environment: ProcessInfo.processInfo.environment)
        #else
        return nil
        #endif
    }()

    /// Debug check runs only: the family's own figures (TSP_FAMILY_FILE, see FamilyFile), loaded into the throwaway folder
    /// in place of the made-up sample family. Nil in every other run.
    static let familyFile: URL? = {
        #if DEBUG
        return ThrowawayRun.familyFile(environment: ProcessInfo.processInfo.environment)
        #else
        return nil
        #endif
    }()

    /// Where the data lives: the real folder, or a debug run's throwaway one.
    static let realPaths: AppPaths = throwaway ?? .standard()
    static let samplePaths = SampleHousehold.paths(beside: realPaths)
    static let sampleKey = "tsp.sampleMode"

    /// The made-up sample family is shown instead of the real data. They live in separate folders and never mix.
    @Published private(set) var sampleMode: Bool
    @Published private(set) var engine: Engine
    @Published var phase: Phase = .starting
    @Published var locked = true
    @Published var unlockMessage: String?
    @Published var people: [Person] = []
    @Published var person: Int? = nil { didSet { if oldValue != person { bump() } } }
    /// US amounts in rupees at the latest rate instead of dollars. One switch in Settings, dollars by default (Harsh,
    /// 2026-11-14: "they just have a toggle button in the settings ... between the US dollar and the rupee").
    @Published var usInRupees = UserDefaults.standard.bool(forKey: "tsp.usInRupees") {
        didSet { UserDefaults.standard.set(usInRupees, forKey: "tsp.usInRupees") }
    }
    /// The Stocks page's India or US tab, kept while pages are rebuilt (opening Settings once sent it back to India).
    @Published var stocksMarket = "in"
    /// Any way of opening a page (the menu, Upload, a Needs you button) leaves the Your Chats screen.
    @Published var screen: Screen = .home { didSet { if chatScreen { chatScreen = false } } }
    @Published var needs: [NeedsYou] = []
    @Published var refresh = 0
    @Published var busy: String?
    @Published var toast: String?
    /// While the app is locked, no window can be asked for (a menu shortcut, or one queued just before locking).
    @Published var sheet: Sheet? { didSet { if locked && sheet != nil { sheet = nil } } }
    @Published var openProperty: Int?
    @Published var openMailbox: Int?

    enum Sheet: Identifiable {
        case settings, history, password(Int), people, brief
        var id: String {
            switch self { case .settings: "settings"; case .history: "history"; case .password(let i): "pw\(i)"; case .people: "people"; case .brief: "brief" }
        }
    }

    private var lastActive = Date()
    private var dailyTimer: Timer?
    private var weeklyTimer: Timer?

    var store: Store { engine.store }

    init() {
        var sample = UserDefaults.standard.bool(forKey: Self.sampleKey)
        #if DEBUG
        if Self.throwaway != nil && ProcessInfo.processInfo.environment["TSP_DEMO"] == "1" { sample = true }
        // A throwaway run can also start on its own (empty) made-up data, for checks that the sample family turns off,
        // such as backups and restore, without changing any saved setting.
        if Self.throwaway != nil && ProcessInfo.processInfo.environment["TSP_DEMO"] == "0" { sample = false }
        // A check run on the family's figures opens them, never the sample family an earlier run left switched on.
        if Self.familyFile != nil { sample = false }
        #endif
        sampleMode = sample
        engine = Self.makeEngine(sample: sample)
    }

    static func makeEngine(sample: Bool) -> Engine {
        if sample { return SampleHousehold.engine(paths: samplePaths) }
        // A debug run on a throwaway folder never reads the real keychain, and a check on the family's figures reads no files.
        guard throwaway != nil else { return Engine(paths: realPaths) }
        let reader: ReadingModel? = familyFile != nil ? FamilyFile.NoReading() : nil
        return Engine(paths: realPaths, secrets: MemorySecretStore(), model: reader)
    }

    func start() async {
        do {
            if sampleMode {
                phase = .working("Opening the sample family")
                let outcome = try await SampleSwitch.enter(sample: { Self.makeEngine(sample: true) }, real: { Self.makeEngine(sample: false) },
                                                           samplePaths: Self.samplePaths)
                adopt(outcome)
            } else {
                try await engine.start()
                if let file = Self.familyFile {
                    phase = .working("Opening the family's figures for checks")
                    try await FamilyFile.load(file, into: engine)
                }
            }
            #if DEBUG
            if Self.throwaway != nil && ProcessInfo.processInfo.environment["TSP_DEMO"] == "1" { locked = false }
            #endif
            phase = .ready
            await reloadPeople()
            await reloadNeeds()
        } catch {
            phase = .failed(error.localizedDescription)
        }
        observeLocking()
    }

    /// Takes over the engine a switch ended on; if it fell back to the real data, sample mode is turned off and the note shown.
    private func adopt(_ outcome: SampleSwitch.Outcome) {
        // A chat belongs to the data it was asked about, so the Ask tab starts afresh on the other side.
        Self.askModel.reset()
        Self.chatsModel.reset()
        Self.memoryModel.reset()
        chatScreen = false
        engine = outcome.engine
        sampleMode = outcome.sample
        UserDefaults.standard.set(outcome.sample, forKey: Self.sampleKey)
        if let note = outcome.note { show(note) }
    }

    // MARK: Sample data

    /// Shows the made-up family. The real data is closed, not touched, and comes back when sample data is removed.
    func showSample() async {
        guard !sampleMode else { return }
        await switchEngine(sample: true, working: "Making the sample family")
        if phase == .ready && sampleMode { show("Sample family loaded. Nothing here is real.") }
    }

    /// Deletes the sample folder in one step and goes back to the real data.
    func removeSample() async {
        guard sampleMode else { return }
        await switchEngine(sample: false, working: "Removing the sample data")
        if phase == .ready && toast == nil { show("Sample data removed") }
    }

    private func switchEngine(sample: Bool, working: String) async {
        Self.askModel.stop()
        Self.chatsModel.stop()
        sheet = nil
        phase = .working(working)
        do {
            // Whatever goes wrong with the sample, this ends on the real data with a plain note.
            if sample {
                await engine.stop()
                adopt(try await SampleSwitch.enter(sample: { Self.makeEngine(sample: true) }, real: { Self.makeEngine(sample: false) },
                                                   samplePaths: Self.samplePaths))
            } else {
                adopt(try await SampleSwitch.leave(engine, real: { Self.makeEngine(sample: false) }, samplePaths: Self.samplePaths))
            }
            screen = .home
            openProperty = nil
            person = nil
            phase = .ready
            await reloadPeople()
            await afterChange()
            // Fresh prices (and the sample mailboxes) for the data now showing.
            Task { await runDaily(force: false) }
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    func label(for personId: Int?) -> String {
        people.first { $0.id == personId }?.label ?? "Everyone"
    }

    // MARK: The assistant

    /// The Ask tab's chat, kept while pages change.
    static let askModel = AskModel()
    /// The Your Chats screen's chat, apart from the Ask tab's, which keeps its own until its "New chat".
    static let chatsModel = AskModel()
    /// The memory page's list, filter and open edit, kept while pages change.
    static let memoryModel = MemoryModel()

    /// The memory page for the data being shown. Its edits are checked as the assistant's saves are; with the stand-ins
    /// (standIns) the money check is one that never leaves the Mac.
    var memoryPage: MemoryPage {
        MemoryPage(engine: engine, check: standIns ? DemoAssistant.moneyCheck(db: engine.db, delay: Self.slowCheck) : MoneyCheck(secrets: engine.secrets, db: engine.db))
    }

    /// Debug runs only: TSP_SLOW_CHECK=seconds slows the sample family's stand-in check, to try the edit box while it checks.
    static let slowCheck: Double = {
        #if DEBUG
        return Double(ProcessInfo.processInfo.environment["TSP_SLOW_CHECK"] ?? "") ?? 0
        #else
        return 0
        #endif
    }()

    /// Opens "What the agent remembers" from a "Why" box, on everyone's notes with no words, so every note the box
    /// showed is listed there.
    func openMemory() {
        Self.memoryModel.showEveryone()
        screen = .memory
        openProperty = nil
        chatScreen = false
    }

    /// The Your Chats screen is showing in place of the page. Clicking any page in the side menu goes back to it.
    @Published var chatScreen = false
    /// Bumped when a chat is saved, renamed or deleted, so the list in the side menu reloads.
    @Published var chatList = 0

    /// Opens a chat (or a new one) on the Your Chats screen.
    func openChat(_ id: Int?) {
        let model = Self.chatsModel
        // Already open there: shown as it is (with any message on show), brought up to date when not answering.
        if model.chat == id {
            chatScreen = true
            if !model.busy { Task { await model.reload(with: assistant) } }
            return
        }
        guard !model.busy else {
            chatScreen = true
            show("This chat is still answering. Open the other one when it has finished.")
            return
        }
        model.newChat()
        model.chat = id
        chatScreen = true
        Task { await model.reload(with: assistant) }
    }

    /// The assistant for the data being shown; with the stand-ins (standIns) it never leaves the Mac.
    /// Every request it makes passes the spending guards first (build step 6), and so does each note's money check.
    var assistant: Assistant {
        Assistant(engine: engine, model: standIns ? DemoAssistant() : nil, tools: standIns ? DemoAssistant.tools : nil,
                  beforeEachRequest: Spending.guardCheck(engine.db))
    }

    /// The Ask tab works with its stand-in now: the sample family, or a check run on the family's figures. With the real
    /// data it switches on only after its spending guards (build step 6, in place) have been tried in a live check with
    /// Harsh's OK (build plan, sections 7 and 10).
    var assistantOn: Bool { standIns }

    /// The assistant, its note check and the daily news are stand-ins that never reach Claude or spend anything: for the
    /// sample family, and for a debug check run on the family's figures.
    var standIns: Bool { sampleMode || Self.familyFile != nil }

    /// Which page is showing, whose figures and which item, sent with each question (the plan, step 5a). Only the page
    /// and what is selected go; the assistant looks figures up with its tools.
    func pageNote() -> String {
        var item: String?
        if screen == .properties, let id = openProperty { item = "the property with id \(id)" }
        if screen == .stocks { item = stocksMarket == "us" ? "the US shares tab" : "the Indian shares tab" }
        return AssistantInstructions.pageNote(page: screen.title, person: person.map { label(for: $0) }, item: item)
    }

    // MARK: Lock

    /// Touch ID when the lid is open; the Mac password otherwise. macOS chooses.
    func unlock() {
        #if DEBUG
        // Debug test runs on a throwaway folder of made-up data never ask for Touch ID. The real data always does.
        let env = ProcessInfo.processInfo.environment
        if Self.throwaway != nil && (env["TSP_DEMO"] == "1" || env["TSP_SNAPSHOT_DIR"] != nil) {
            locked = false; startDailyWork(); if people.isEmpty { sheet = .people }; return
        }
        #endif
        let context = LAContext()
        context.localizedCancelTitle = "Not now"
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            unlockMessage = "This Mac has no password set, so the app can't be locked."
            locked = false
            if people.isEmpty { sheet = .people }
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "open The Sahrawat Portfolio") { ok, _ in
            Task { @MainActor in
                if ok {
                    self.locked = false
                    self.unlockMessage = nil
                    self.lastActive = Date()
                    self.startDailyWork()
                    // The first time, ask for the family's names now (asked while locked, the request was refused).
                    if self.people.isEmpty { self.sheet = .people }
                } else {
                    self.unlockMessage = "Not unlocked."
                }
            }
        }
    }

    /// Locking closes any open window first (Settings, History, People, a password box), so nothing stays on top of
    /// the lock screen, and none can be opened until it is unlocked.
    /// A question being answered is stopped too, so nothing more is asked or changed while the app is locked. A change
    /// already under way finishes and is saved with its chat, so its card and Undo are there after unlocking.
    func lock() { sheet = nil; Self.askModel.stop(); Self.chatsModel.stop(); locked = true }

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
        // The weekly reading: sends waiting files after Sunday 7 PM and picks up answers, checking every 10 minutes.
        Task { await runWeekly() }
        weeklyTimer = Timer.scheduledTimer(withTimeInterval: 10 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.runWeekly() }
        }
    }

    func runWeekly() async {
        guard phase == .ready, busy == nil, !sampleMode, let s = await engine.runWeekly(), !s.isEmpty else { return }
        var bits: [String] = []
        if s.saved > 0 { bits.append("\(s.saved) file\(s.saved == 1 ? "" : "s") read in the weekly run") }
        if s.sent > 0 { bits.append("\(s.sent) file\(s.sent == 1 ? "" : "s") sent for this week's reading") }
        if s.failed > 0 { bits.append("\(s.failed) couldn't be read") }
        await afterChange(bits.isEmpty ? nil : bits.joined(separator: " · "))
    }

    func runDaily(force: Bool) async {
        // The scheduled check runs while locked (it shows nothing); a check asked for by hand waits for the unlock.
        guard phase == .ready, busy == nil, !(force && locked) else { return }
        busy = force ? "Checking prices and mail" : nil
        let result = await engine.runDaily(force: force)
        busy = nil
        if let result {
            var bits: [String] = []
            if let p = result.prices, p.funds + p.stocks > 0 { bits.append("\(p.funds + p.stocks) prices updated") }
            if let m = result.mail, m.documents > 0 { bits.append("\(m.documents) new from mail") }
            await afterChange(bits.isEmpty ? (force ? "Everything is up to date" : nil) : bits.joined(separator: " · "))
        } else {
            // Nothing came in, but a new day may have begun: cards that go by the day (a note's day to look again) show.
            await reloadNeeds()
        }
        // The daily news (build step 8) follows the daily job in a task of its own, so the prices and mail result shows
        // without waiting for it; it runs once a day after 7 AM India time, one run at a time. Like the scheduled check,
        // it shows nothing while locked. It runs only while the assistant is on: offline with the stand-ins for now;
        // real data once the live check is done.
        if assistantOn {
            let news = standIns ? DailyNews.sample(db: engine.db)
                : DailyNews(db: engine.db, secrets: engine.secrets, feeds: NewsFeeds(db: engine.db), guardCheck: Spending.guardCheck(engine.db),
                            notes: { [engine] in (try? await engine.memory?.current()) ?? [] })
            Task {
                let attempt = await news.runIfDue()
                if attempt == .ran || attempt == .gaveUp { await afterChange() }
            }
        }
    }

    /// "Ask about this" on a news card: the Ask tab opens with the item named in the question box, ready to finish.
    func askAbout(news id: Int) {
        Task {
            guard let item = await DailyNews.item(engine.db, id: id) else { return }
            Self.askModel.draft = "About this news from \(item.source): \"\(item.title)\". "
            Self.askModel.draftFromNews = true
            UserDefaults.standard.set("ask", forKey: "tsp.sideTab")
        }
    }

    /// "Ask about this" on a look-again card: the Ask tab opens with the note's words in the question box, ready to finish.
    func askAbout(note id: Int) {
        Task {
            guard let note = try? await engine.memory?.current().first(where: { $0.noteId == id }) else {
                show("That note isn't there any more.")
                await reloadNeeds()
                return
            }
            Self.askModel.draft = LookAgain.askDraft(note.body)
            Self.askModel.draftFromNews = false
            UserDefaults.standard.set("ask", forKey: "tsp.sideTab")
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
