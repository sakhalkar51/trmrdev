// trmrdev.app — the Spotlight entry point.
//
// Two ways in, one launcher behind both:
//
//   Cmd-Space, trmrdev, Return   the app opens on its window (Picker.swift):
//                                stock SwiftUI — List, .searchable,
//                                NavigationStack — keyboard driven.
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
import SwiftUI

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
struct Repo: AppEntity, Hashable {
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
    /// The repos the window would show: hidden ones are left out here too.
    func suggestedEntities() async throws -> [Repo] {
        let hidden = HiddenRepos.load()
        let repos = Repo.all().filter { !hidden.contains($0.id) }
        return repos.filter { $0.state != nil } + repos.filter { $0.state == nil }
    }

    func entities(matching string: String) async throws -> [Repo] {
        let hidden = HiddenRepos.load()
        return Repo.all().filter { !hidden.contains($0.id) && $0.id.localizedCaseInsensitiveContains(string) }
    }
}

// MARK: - Intents

/// Run `action` on `repo`, or, with no repo, open the window narrowed to it.
/// The app comes forward for either (openAppWhenRun); with a repo the window
/// then shows what happened, and stays.
@MainActor
func perform(_ action: WorkspaceAction, on repo: Repo?) async throws {
    guard let repo else {
        PickerModel.shared.show(scope: action)
        return
    }
    let flag = action.rawValue
    _ = try await Task.detached { try Launcher.run([flag, "--repo", repo.id]) }.value
    PickerModel.shared.finished(action, on: repo)
    PickerModel.shared.show(scope: nil)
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

// MARK: - The app

/// An ordinary SwiftUI app: one Window scene, the system's menus (⌘Q, ⌘W,
/// ⌘M, Edit), and a Dock icon that brings the window back.
@main
struct TrmrdevApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("trmrdev", id: "main") {
            PickerView(model: PickerModel.shared)
        }
        .defaultSize(width: 640, height: 520)
        .windowResizability(.contentMinSize)
    }
}

/// Closing the window leaves trmrdev running, as on any Mac app; ⌘Q quits.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Notifier.setUp()
        // The launcher fullscreens Rex and the companion apps through
        // Accessibility, and macOS counts that as this app's doing. Without
        // the permission it is refused silently; with a grant left over from
        // an older build ("Failed to match existing code requirement") too.
        // Ask now, with the system's own prompt, so it is never silent.
        // The value of kAXTrustedCheckOptionPrompt, which Swift 6 will not
        // read directly (a global var, so not concurrency-safe).
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
