// trmrdev.app — the Spotlight entry point.
//
// Two ways in, one launcher behind both:
//
//   Cmd-Space, trmrdev, Return   the app opens on its window (Picker.swift):
//                                stock SwiftUI — List, .searchable,
//                                NavigationStack — keyboard driven.
//   Cmd-Space, trmrdev, Tab      Spotlight offers Workspace (WorkspaceIntent
//                                below), whose fields fill in order, Tab
//                                between them: the host (this Mac by its own
//                                host name, a known host, or one typed in),
//                                a repo on it, and the action — Set up,
//                                Suspend, Kill. Return runs it in the
//                                background; with a field left empty, the
//                                window opens at the furthest step known.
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

    /// "<name>\t<open|suspended>" per open workspace, from Rex via the
    /// launcher. A remote one is named "<repo>@<host>", which is its Repo.id.
    static func states() -> [String: String] {
        guard let text = try? run(["--list-open"]) else { return [:] }
        var states: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: "\t")
            if fields.count == 2 { states[String(fields[0])] = String(fields[1]) }
        }
        return states
    }

    /// The hosts the Where? list offers: used before, or online on the
    /// tailnet — the same set as the terminal's fzf picker.
    static func hosts() -> [KnownHost] {
        guard let text = try? run(["--list-hosts"]) else { return [] }
        return text.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: "\t")
            guard fields.count == 2 else { return nil }
            let flags = fields[1].split(separator: ",")
            return KnownHost(name: String(fields[0]),
                             used: flags.first == "yes", online: flags.last == "yes")
        }
    }

    /// A host's repos, over ssh. Slow, or failing with the launcher's fix
    /// (key login, tailscale): always called off the main thread. Saves the
    /// list for cachedRepos.
    static func remoteRepos(_ host: String) throws -> [String] {
        try run(["--list-repos", "--host", host])
            .split(separator: "\n").map(String.init)
    }

    /// A host's repos as last fetched, without ssh; empty if never fetched.
    static func cachedRepos(_ host: String) -> [String] {
        ((try? run(["--list-repos", "--cached", "--host", host])) ?? "")
            .split(separator: "\n").map(String.init)
    }

    /// This Mac's own host name: what Spotlight offers for "local".
    static func thisHost() -> String {
        let name = ((try? run(["--this-host"])) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "localhost" : name
    }
}

/// A host the Where? list offers.
struct KnownHost: Hashable, Identifiable {
    let name: String
    let used: Bool     // connected to before
    let online: Bool   // a peer on the tailnet right now
    var id: String { name }
}

// MARK: - Repos

/// A repo to open a workspace for: a directory under ~/dev here, or one by
/// name on a host (in ~/dev or ~/Work there).
struct Repo: AppEntity, Hashable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Repo"
    static let defaultQuery = RepoQuery()

    /// The name here; "<name>@<host>" for a remote one, as the launcher's
    /// --list-open and the Rex session label name it.
    let id: String
    let name: String
    let host: String?
    let state: String?   // "open", "suspended", or nil when not open

    init(name: String, host: String? = nil, state: String?) {
        self.id = host.map { "\(name)@\($0)" } ?? name
        self.name = name
        self.host = host
        self.state = state
    }

    var displayRepresentation: DisplayRepresentation {
        if let state {
            DisplayRepresentation(title: "\(id)", subtitle: "\(state)")
        } else {
            DisplayRepresentation(title: "\(id)")
        }
    }

    /// Which repo, as launcher flags.
    var arguments: [String] {
        ["--repo", name] + (host.map { ["--host", $0] } ?? [])
    }

    var place: Place { host.map(Place.host) ?? .local }

    /// This Mac's repos: the folders under ~/dev.
    static func local(states: [String: String]) -> [Repo] {
        let dev = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("dev")
        let names = (try? FileManager.default.contentsOfDirectory(
            at: dev, includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]))?
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .map(\.lastPathComponent)
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending } ?? []
        return names.map { Repo(name: $0, state: states[$0]) }
    }

    /// The remote workspaces open now. Only these, of a host's repos, are
    /// known without asking the host over ssh.
    static func openRemote(states: [String: String]) -> [Repo] {
        states.compactMap { id, state -> Repo? in
            guard let at = id.firstIndex(of: "@") else { return nil }
            return Repo(name: String(id[..<at]), host: String(id[id.index(after: at)...]), state: state)
        }
        .sorted { $0.id.localizedCaseInsensitiveCompare($1.id) == .orderedAscending }
    }

    /// Everything known without ssh: this Mac's repos, and the remote
    /// workspaces open now. What Spotlight offers — it never waits on a host.
    static func all() -> [Repo] {
        let states = Launcher.states()
        return local(states: states) + openRemote(states: states)
    }
}

extension Repo {
    /// The repos Spotlight suggests once a host is chosen. This Mac's are
    /// read from ~/dev. A host's come from the list saved the last time it
    /// was fetched, at once, while a fresh fetch updates it behind for next
    /// time; only a host never fetched makes Spotlight wait on ssh, once.
    static func on(_ host: HostEntity) -> [Repo] {
        let states = Launcher.states()
        if host.isLocal { return local(states: states) }
        let name = host.id
        var names = Launcher.cachedRepos(name)
        if names.isEmpty {
            names = (try? Launcher.remoteRepos(name)) ?? []
        } else {
            Task.detached { _ = try? Launcher.remoteRepos(name) }
        }
        return names.map { Repo(name: $0, host: name, state: states["\($0)@\(name)"]) }
    }

    /// A Repo from its id alone — "name" here, "name@host" there — so a
    /// repo Spotlight already chose resolves without listing anything.
    static func resolve(_ id: String, states: [String: String]) -> Repo {
        guard let at = id.firstIndex(of: "@") else { return Repo(name: id, state: states[id]) }
        return Repo(name: String(id[..<at]), host: String(id[id.index(after: at)...]), state: states[id])
    }
}

/// The repo field's suggestions follow the host field: that host's repos.
struct RepoQuery: EntityStringQuery {
    @IntentParameterDependency<WorkspaceIntent>(\.$host)
    var workspace

    func entities(for identifiers: [String]) async throws -> [Repo] {
        let states = Launcher.states()
        return identifiers.map { Repo.resolve($0, states: states) }
    }

    /// Open workspaces first: the likeliest to suspend, kill or set up
    /// again. Hidden repos are left out, as in the window.
    func suggestedEntities() async throws -> [Repo] {
        let hidden = HiddenRepos.load()
        let chosen: HostEntity? = workspace?.host
        let all: [Repo]
        if let chosen {
            all = Repo.on(chosen)
        } else {
            all = Repo.all()
        }
        let repos = all.filter { !hidden.contains($0.id) }
        return repos.filter { $0.state != nil } + repos.filter { $0.state == nil }
    }

    func entities(matching string: String) async throws -> [Repo] {
        try await suggestedEntities().filter { $0.name.localizedCaseInsensitiveContains(string) }
    }
}

// MARK: - Hosts

/// Where a workspace runs, as Spotlight's host field offers it: this Mac by
/// its own host name, each known host, or a name typed in.
struct HostEntity: AppEntity, Hashable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Host"
    static let defaultQuery = HostQuery()

    let id: String       // the host name, this Mac's included
    let isLocal: Bool
    let note: String     // "this Mac", "online", "used before", "new host"

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(id)", subtitle: "\(note)",
                              image: .init(systemName: isLocal ? "laptopcomputer" : "server.rack"))
    }

    /// This Mac first, then the known hosts — the Where? list's order.
    static func all() -> [HostEntity] {
        let local = Launcher.thisHost()
        return [HostEntity(id: local, isLocal: true, note: "this Mac")]
            + Launcher.hosts().filter { $0.name != local }.map {
                HostEntity(id: $0.name, isLocal: false, note: $0.online ? "online" : "used before")
            }
    }
}

struct HostQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [HostEntity] {
        let known = HostEntity.all()
        return identifiers.map { id in
            known.first { $0.id == id } ?? HostEntity(id: id, isLocal: false, note: "new host")
        }
    }

    func suggestedEntities() async throws -> [HostEntity] { HostEntity.all() }

    /// What is typed narrows the list; a name that matches no known host
    /// is offered too, so a new host can be typed in, as in the terminal.
    func entities(matching string: String) async throws -> [HostEntity] {
        let typed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        let known = HostEntity.all()
        let matching = typed.isEmpty ? known
            : known.filter { $0.id.localizedCaseInsensitiveContains(typed) }
        guard isHostName(typed), !known.contains(where: { $0.id == typed }) else { return matching }
        return matching + [HostEntity(id: typed, isLocal: false, note: "new host")]
    }
}

// MARK: - The intent

/// The action field: what to do to the workspace.
enum WorkspaceVerb: String, AppEnum {
    case setUp, suspend, kill

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Action"
    static let caseDisplayRepresentations: [WorkspaceVerb: DisplayRepresentation] = [
        .setUp: DisplayRepresentation(title: "Set up", subtitle: "Open it, put back what is closed, or resume it",
                                      image: .init(systemName: "play.rectangle")),
        .suspend: DisplayRepresentation(title: "Suspend", subtitle: "Stop servers and apps, keep the Rex session",
                                        image: .init(systemName: "pause.rectangle")),
        .kill: DisplayRepresentation(title: "Kill", subtitle: "End the Rex session with every tab in it",
                                     image: .init(systemName: "xmark.rectangle")),
    ]

    var action: WorkspaceAction {
        switch self {
        case .setUp: .setUp
        case .suspend: .suspend
        case .kill: .kill
        }
    }
}

/// Cmd-Space, trmrdev, Tab: Workspace, whose fields are filled in Spotlight
/// in order, Tab between them — host, then a repo on it, then the action.
///
/// Every field is optional: Spotlight runs an action whose required field
/// is empty by silently denying it, with no screen to ask on. Given all
/// three, it runs in the background and a notification says what happened;
/// given fewer, the window opens at the furthest step known — the host's
/// repos, or Where?.
struct WorkspaceIntent: AppIntent {
    static let title: LocalizedStringResource = "Workspace"
    static let description = IntentDescription(
        "Choose a host, a repo on it, and what to do to its workspace: set it up, suspend it or kill it.")

    @Parameter(title: "Host") var host: HostEntity?
    @Parameter(title: "Repo") var repo: Repo?
    @Parameter(title: "Action") var verb: WorkspaceVerb?

    static var parameterSummary: some ParameterSummary {
        Summary("\(\.$host) \(\.$repo) \(\.$verb)")
    }

    /// The outcome is a notification, awaited (Notifier.deliver) because
    /// the app is suspended as soon as this returns. Not a ProvidesDialog
    /// result too: with one, Spotlight stopped offering the fields after Tab.
    @MainActor func perform() async throws -> some IntentResult {
        guard let host, let repo, let verb else {
            PickerModel.shared.show(place: host.map { $0.isLocal ? .local : .host($0.id) })
            return .result()
        }
        // The host field decides where, whatever host the repo came with.
        let target = Repo(name: repo.name, host: host.isLocal ? nil : host.id, state: repo.state)
        let action = verb.action
        let arguments = [action.rawValue] + target.arguments
        do {
            _ = try await Task.detached { try Launcher.run(arguments) }.value
        } catch {
            let reason = (error as? Launcher.Failure)?.message ?? "\(error)"
            await Notifier.deliver("\(action.title) \(target.id) failed", reason)
            return .result()
        }
        await Notifier.deliver("\(action.done) \(target.id)")
        PickerModel.shared.reload()
        return .result()
    }
}

/// What Spotlight offers after Tab. Phrases must name the app.
struct TrmrdevShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: WorkspaceIntent(),
                    phrases: ["\(.applicationName) workspace",
                              "Open a \(.applicationName) workspace"],
                    shortTitle: "Workspace", systemImageName: "rectangle.stack")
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
        // Backspace goes back a page: every key-down in the app passes here
        // first, whatever view holds the focus (see PickerModel.backKey).
        // Returning nil spends the key; the event otherwise goes on as usual.
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { PickerModel.shared.backKey(event) } ? nil : event
        }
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
