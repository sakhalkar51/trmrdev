// trmrdev.app — the Spotlight entry point.
//
// Two ways in, one launcher behind both:
//
//   Cmd-Space, trmrdev, Return   the app opens on the picker (Picker.swift):
//                                a keyboard-only Liquid Glass panel.
//   Cmd-Space, trmrdev, Tab      Spotlight lists the App Intents below —
//                                Set up, Suspend, Kill. Given a repo, one
//                                runs at once; given none, which is what Tab
//                                does, it opens the picker narrowed to that
//                                action. An action never asks for its repo
//                                itself: Spotlight runs it with no screen to
//                                ask on, and the request is silently denied.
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
struct Repo: AppEntity, Equatable {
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

/// Run `action` on `repo`, or, with no repo, open the picker narrowed to it.
/// The app comes forward for either (openAppWhenRun), because the picker
/// needs a screen; with a repo the app quits once the action is done.
@MainActor
func perform(_ action: WorkspaceAction, on repo: Repo?) async throws {
    AppState.intentsRunning += 1
    defer { AppState.intentsRunning -= 1 }
    guard let repo else {
        PickerController.shared.show(scope: action)
        return
    }
    // A full picker the launch itself opened is not wanted when the action
    // already knows its repo.
    if PickerController.shared.isShowing { PickerController.shared.close() }
    let flag = action.rawValue
    _ = try await Task.detached { try Launcher.run([flag, "--repo", repo.id]) }.value
    AppState.quitWhenIdle()
}

struct SetUpWorkspace: AppIntent {
    static let title: LocalizedStringResource = "Set Up Workspace"
    static let description = IntentDescription(
        "Open the repo's workspace in Rex, or converge it if it is open: closed tabs and panes come back, a suspended one resumes.")
    static let openAppWhenRun = true

    @Parameter(title: "Repo") var repo: Repo?

    @MainActor func perform() async throws -> some IntentResult {
        try await trmrdev.perform(.setUp, on: repo)
        return .result()
    }
}

struct SuspendWorkspace: AppIntent {
    static let title: LocalizedStringResource = "Suspend Workspace"
    static let description = IntentDescription(
        "Stop the repo's dev servers and the apps trmrdev started, keeping the Rex session for the next set up.")
    static let openAppWhenRun = true

    @Parameter(title: "Repo") var repo: Repo?

    @MainActor func perform() async throws -> some IntentResult {
        try await trmrdev.perform(.suspend, on: repo)
        return .result()
    }
}

struct KillWorkspace: AppIntent {
    static let title: LocalizedStringResource = "Kill Workspace"
    static let description = IntentDescription(
        "Suspend the repo's workspace and end its Rex session, with every tab and pane in it.")
    static let openAppWhenRun = true

    @Parameter(title: "Repo") var repo: Repo?

    @MainActor func perform() async throws -> some IntentResult {
        try await trmrdev.perform(.kill, on: repo)
        return .result()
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

/// The app lives only while it has something to show or do: it quits when
/// the picker closes, or when an intent run with a repo is done.
@MainActor
enum AppState {
    static var intentsRunning = 0

    static func quitWhenIdle() {
        // Later, not now: an intent's result must reach the system before the
        // process goes, and a picker may have opened meanwhile.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            if intentsRunning == 0 && !PickerController.shared.isShowing {
                NSApp.terminate(nil)
            }
        }
    }
}

/// Opening the app shows the full picker. An intent that arrives as well —
/// opening the app to run one can send the same "open application" event —
/// either re-scopes that picker or runs and leaves it to close.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        for event in [kAEOpenApplication, kAEReopenApplication] {
            NSAppleEventManager.shared().setEventHandler(
                self, andSelector: #selector(openApplication(_:reply:)),
                forEventClass: AEEventClass(kCoreEventClass),
                andEventID: AEEventID(event))
        }
        PickerController.shared.onClose = { AppState.quitWhenIdle() }
    }

    func applicationDidResignActive(_ notification: Notification) {
        PickerController.shared.appResigned()
    }

    @objc func openApplication(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        // Give an intent that launched the app a moment to claim the picker
        // with its own scope first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            if AppState.intentsRunning == 0 && !PickerController.shared.isShowing {
                PickerController.shared.show(scope: nil)
            }
        }
    }
}

@main
struct TrmrdevMain {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        // An accessory app: no Dock icon or menu bar of its own, like a panel
        // summoned from Spotlight should be.
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
