import AppKit
import ServiceManagement
import SwiftUI

@MainActor
final class Model: ObservableObject {
    @Published var running = false
    @Published var lastRun: Date?
    @Published var lastKept = 0
    @Published var lastError: String?
    @Published var recent: [DoneEntry] = State.load().recent
    @Published var paused = UserDefaults.standard.bool(forKey: "paused") {
        didSet { UserDefaults.standard.set(paused, forKey: "paused") }
    }
    @Published var loginItemStatus = SMAppService.mainApp.status
    @Published var reviewing = false
    @Published var reviewError: String?
    @Published var latestReview = Review.latest()
    /// Last successful review; the next one covers the time since, at most 7 days.
    private var lastReview: Date? {
        get { UserDefaults.standard.object(forKey: "lastReview") as? Date }
        set { UserDefaults.standard.set(newValue, forKey: "lastReview") }
    }
    private var lastReviewAttempt: Date?

    private var timer: Timer?

    init() {
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        tick()
    }

    var doneToday: Int {
        recent.filter { Calendar.current.isDateInToday($0.time) }.count
    }

    func tick() {
        if !paused { runNow() }
        reviewIfDue()
    }

    /// Once a day after 09:00 local; a failed attempt is retried after an hour.
    func reviewIfDue() {
        let now = Date(), cal = Calendar.current
        guard !paused, cal.component(.hour, from: now) >= 9,
              !(lastReview.map(cal.isDateInToday) ?? false),
              lastReviewAttempt.map({ now.timeIntervalSince($0) > 3600 }) ?? true else { return }
        reviewNow()
    }

    func reviewNow() {
        guard !reviewing else { return }
        reviewing = true
        lastReviewAttempt = Date()
        let since = max(lastReview ?? .distantPast, Date().addingTimeInterval(-7 * 86400))
        Task {
            do {
                latestReview = try await Task.detached { try await Review.runAndSave(since: since) }.value
                lastReview = Date()
                reviewError = nil
            } catch {
                reviewError = error.localizedDescription
                Log.write("review error: \(error.localizedDescription)", echo: false)
            }
            reviewing = false
        }
    }

    func runNow() {
        guard !running else { return }
        running = true
        Task {
            do {
                let result = try await Task.detached { try await Triage.run(apply: true) }.value
                recent = State.load().recent
                lastKept = result.kept
                lastError = nil
            } catch {
                lastError = error.localizedDescription
                Log.write("error: \(error.localizedDescription)", echo: false)
            }
            lastRun = Date()
            running = false
        }
    }

    func toggleLoginItem() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            lastError = "Launch at login: \(error.localizedDescription)"
        }
        loginItemStatus = SMAppService.mainApp.status
    }
}

struct TriageApp: App {
    @StateObject private var model = Model()

    var body: some Scene {
        MenuBarExtra {
            MenuContent(model: model)
        } label: {
            if model.lastError != nil {
                Image(systemName: "exclamationmark.triangle")
            } else if model.paused {
                Image(systemName: "bell.slash")
            } else {
                Image(systemName: "bell.badge")
                Text("\(model.doneToday)")
            }
        }
    }
}

struct MenuContent: View {
    @ObservedObject var model: Model

    var body: some View {
        if let error = model.lastError {
            Text("⚠️ \(error)")
        }
        Text(status)
        Text("\(model.doneToday) marked done today")
        Divider()
        Text("Recently done")
        ForEach(model.recent.prefix(15)) { e in
            Button("\(e.time.formatted(date: .omitted, time: .shortened))  \(e.repo.split(separator: "/").last ?? ""): \(e.title.prefix(60))  [\(e.rule)]") {
                if let url = URL(string: e.url) { NSWorkspace.shared.open(url) }
            }
        }
        Divider()
        if let error = model.reviewError {
            Text("⚠️ Review: \(error.prefix(80))")
        }
        if let review = model.latestReview {
            Button("Open review \(review.deletingPathExtension().lastPathComponent)") { NSWorkspace.shared.open(review) }
        }
        Button(model.reviewing ? "Reviewing…" : "Review now") { model.reviewNow() }
            .disabled(model.reviewing)
        Button("Edit review prompt") {
            _ = Review.prompt()
            NSWorkspace.shared.open(Review.promptURL)
        }
        Divider()
        Button(model.running ? "Running…" : "Run now") { model.runNow() }
            .disabled(model.running)
            .keyboardShortcut("r")
        Button(model.paused ? "Resume" : "Pause") { model.paused.toggle() }
        Button("Open GitHub Done view") {
            NSWorkspace.shared.open(URL(string: "https://github.com/notifications?query=is%3Adone")!)
        }
        Button("Edit config") { NSWorkspace.shared.open(ConfigLoader.path) }
        Button("Open log") { NSWorkspace.shared.open(Log.url) }
        Toggle("Launch at login", isOn: Binding(get: { model.loginItemStatus == .enabled }, set: { _ in model.toggleLoginItem() }))
        if model.loginItemStatus == .requiresApproval {
            Text("Approve in System Settings › General › Login Items")
        }
        Divider()
        Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }

    private var status: String {
        if model.paused { return "Paused" }
        guard let last = model.lastRun else { return "Starting…" }
        return "Last run \(last.formatted(date: .omitted, time: .standard)), \(model.lastKept) left in inbox"
    }
}
