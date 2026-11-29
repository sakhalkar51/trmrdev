// trmrdev.app — the Spotlight entry point.
//
// Two ways in, one launcher behind both:
//
//   Cmd-Space, trmrdev, Return   the app opens and runs the bundled picker
//                                (Picker.scpt, compiled from
//                                trmrdev.applescript): keyboard-only lists.
//   Cmd-Space, trmrdev, Tab      Spotlight lists the App Intents below —
//                                Set up, Suspend, Kill — each asking for a
//                                repo. That list is why this is Swift: an
//                                AppleScript app cannot declare intents.
//
// Every action is `trmrdev.py` with flags; nothing here knows how a workspace
// is built. The launcher's path is baked into Info.plist (TrmrdevLauncher)
// by `make app`.

import AppIntents
import AppKit
import Foundation

// MARK: - The launcher

enum Launcher {
    static var path: String {
        Bundle.main.object(forInfoDictionaryKey: "TrmrdevLauncher") as? String ?? ""
    }

    struct Failure: Error, CustomLocalizedStringResourceConvertible {
        let message: String
        var localizedStringResource: LocalizedStringResource { "\(message)" }
    }

    /// Run the launcher and return its stdout. stderr carries its warnings
    /// (an app not installed, a permission missing) on a successful run, so
    /// it is only surfaced when the exit status says the run failed.
    @discardableResult
    static func run(_ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        do { try process.run() } catch {
            throw Failure(message: "cannot run \(path): \(error.localizedDescription)")
        }
        let stdout = out.fileHandleForReading.readDataToEndOfFile()
        let stderr = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let text = String(decoding: stderr, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure(message: text.isEmpty ? "trmrdev exited \(process.terminationStatus)" : text)
        }
        return String(decoding: stdout, as: UTF8.self)
    }

    /// "<repo>\t<open|suspended>" per open workspace, from Rex via the launcher.
    static func states() -> [String: String] {
        guard let text = try? run(["--list-open"]) else { return [:] }
        var states: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: "\t")
            if fields.count == 2 { states[String(fields[0])] = String(fields[1]) }
        }
        return states
    }
}

// MARK: - Repos

/// A directory under ~/dev — the same set the picker and `trmrdev` offer.
struct Repo: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Repo"
    static let defaultQuery = RepoQuery()

    let id: String
    let state: String?   // "open", "suspended", or nil when not open

    var displayRepresentation: DisplayRepresentation {
        if let state {
            DisplayRepresentation(title: "\(id)", subtitle: "\(state)")
        } else {
            DisplayRepresentation(title: "\(id)")
        }
    }

    static func all() -> [Repo] {
        let dev = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("dev")
        let names = (try? FileManager.default.contentsOfDirectory(
            at: dev, includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]))?
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .map(\.lastPathComponent)
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending } ?? []
        let states = Launcher.states()
        return names.map { Repo(id: $0, state: states[$0]) }
    }
}

struct RepoQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [Repo] {
        Repo.all().filter { identifiers.contains($0.id) }
    }

    /// Open workspaces first: they are what Suspend and Kill act on, and the
    /// likeliest target of Set up again.
    func suggestedEntities() async throws -> [Repo] {
        let repos = Repo.all()
        return repos.filter { $0.state != nil } + repos.filter { $0.state == nil }
    }

    func entities(matching string: String) async throws -> [Repo] {
        Repo.all().filter { $0.id.localizedCaseInsensitiveContains(string) }
    }
}

// MARK: - Intents

struct SetUpWorkspace: AppIntent {
    static let title: LocalizedStringResource = "Set Up Workspace"
    static let description = IntentDescription(
        "Open the repo's workspace in Rex, or converge it if it is open: closed tabs and panes come back, a suspended one resumes.")

    @Parameter(title: "Repo") var repo: Repo

    func perform() async throws -> some IntentResult & ProvidesDialog {
        try Launcher.run(["--no-upgrade", "--repo", repo.id])
        return .result(dialog: "\(repo.id) is set up.")
    }
}

struct SuspendWorkspace: AppIntent {
    static let title: LocalizedStringResource = "Suspend Workspace"
    static let description = IntentDescription(
        "Stop the repo's dev servers and the apps trmrdev started, keeping the Rex session for the next set up.")

    @Parameter(title: "Repo") var repo: Repo

    func perform() async throws -> some IntentResult & ProvidesDialog {
        try Launcher.run(["--suspend", "--repo", repo.id])
        return .result(dialog: "\(repo.id) is suspended.")
    }
}

struct KillWorkspace: AppIntent {
    static let title: LocalizedStringResource = "Kill Workspace"
    static let description = IntentDescription(
        "Suspend the repo's workspace and end its Rex session, with every tab and pane in it.")

    @Parameter(title: "Repo") var repo: Repo

    func perform() async throws -> some IntentResult & ProvidesDialog {
        try Launcher.run(["--kill", "--repo", repo.id])
        return .result(dialog: "\(repo.id) is killed.")
    }
}

/// What Spotlight offers after Tab. Phrases must name the app.
struct TrmrdevShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: SetUpWorkspace(),
                    phrases: ["Set up a \(.applicationName) workspace"],
                    shortTitle: "Set Up", systemImageName: "play.rectangle")
        AppShortcut(intent: SuspendWorkspace(),
                    phrases: ["Suspend a \(.applicationName) workspace"],
                    shortTitle: "Suspend", systemImageName: "pause.rectangle")
        AppShortcut(intent: KillWorkspace(),
                    phrases: ["Kill a \(.applicationName) workspace"],
                    shortTitle: "Kill", systemImageName: "xmark.rectangle")
    }
}

// MARK: - Opening the app

/// Opening the app runs the picker and quits. A launch that is not the user
/// opening it — the system starting the app to perform an intent — sends no
/// "open application" event, and gets no picker.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var pickerShown = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(openApplication(_:reply:)),
            forEventClass: AEEventClass(kCoreEventClass),
            andEventID: AEEventID(kAEOpenApplication))
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(openApplication(_:reply:)),
            forEventClass: AEEventClass(kCoreEventClass),
            andEventID: AEEventID(kAEReopenApplication))
    }

    @objc func openApplication(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard !pickerShown else { return }
        pickerShown = true
        // Let launch finish before the picker takes over the run loop.
        DispatchQueue.main.async { self.runPicker() }
    }

    private func runPicker() {
        NSApp.activate()
        guard let url = Bundle.main.url(forResource: "Picker", withExtension: "scpt"),
              let script = NSAppleScript(contentsOf: url, error: nil) else {
            let alert = NSAlert()
            alert.messageText = "trmrdev: the picker is missing from the app"
            alert.informativeText = "Rebuild it with `make app`."
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        var error: NSDictionary?
        script.executeAndReturnError(&error)
        NSApp.terminate(nil)
    }
}

@main
struct TrmrdevMain {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}
