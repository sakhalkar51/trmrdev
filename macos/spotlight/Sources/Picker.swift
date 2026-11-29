// trmrdev's window, in stock SwiftUI: a List of repos with selection, a
// .searchable toolbar field, and a NavigationStack that pushes an open repo's
// actions. Liquid Glass, corners, selection highlight, toolbar and back
// button are all the system's own, over a glass window (Glass.swift).
//
// The keys the system already gives a List — ↑ ↓, Page Up / Page Down,
// type-to-jump — are left to it. Added on top:
//
//   Return       choose the selected row
//   Backspace    back from an open repo's actions
//   Tab ⇧Tab     move through the rows
//   ⌘E           edit mode: choose which repos to show (Return, Space or the
//                row's button toggles one; ⌘E again or Done to finish)
//   Esc          nothing (closing is ⌘W / ⌘Q, from the menu bar)
//
// With the mouse, a click only selects a row; each row's button acts. Every
// action is `trmrdev.py` with flags, run through Launcher.

import AppIntents
import AppKit
import SwiftUI

// MARK: - Actions

/// What can be done to a workspace. The raw value is the launcher's flag.
enum WorkspaceAction: String, CaseIterable, Identifiable {
    case setUp = "--no-upgrade"
    case suspend = "--suspend"
    case kill = "--kill"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .setUp: "Set up"
        case .suspend: "Suspend"
        case .kill: "Kill"
        }
    }

    /// What the notification says once the action is done.
    var done: String {
        switch self {
        case .setUp: "Set up"
        case .suspend: "Suspended"
        case .kill: "Killed"
        }
    }

    var detail: String {
        switch self {
        case .setUp: "Open it, put back what is closed, or resume it"
        case .suspend: "Stop servers and apps, keep the Rex session"
        case .kill: "End the Rex session with every tab in it"
        }
    }

    var symbol: String {
        switch self {
        case .setUp: "play.rectangle"
        case .suspend: "pause.rectangle"
        case .kill: "xmark.rectangle"
        }
    }

    /// Which repos the action can apply to.
    func applies(to repo: Repo) -> Bool {
        switch self {
        case .setUp: true
        case .suspend: repo.state == "open"
        case .kill: repo.state != nil
        }
    }

    /// The actions offered for an open or suspended repo.
    static func offered(for repo: Repo) -> [WorkspaceAction] {
        repo.state == "suspended" ? [.setUp, .kill] : [.setUp, .suspend, .kill]
    }
}

// MARK: - Model

/// The window's state. One instance, shared with the App Intents, which
/// narrow it or report into it.
@MainActor @Observable
final class PickerModel {
    static let shared = PickerModel()

    /// The action a Spotlight Tab action asked for; nil lists every repo.
    var scope: WorkspaceAction?
    var query = ""
    var repos: [Repo] = []
    var selection: Repo.ID?
    /// Pushed when an open or suspended repo is chosen: its actions.
    var path: [Repo] = []
    var actionSelection: WorkspaceAction.ID?
    /// The action running now, and on which repo: its button shows the
    /// loading state, and every other button waits.
    var running: (action: WorkspaceAction, repo: Repo.ID)?
    var busy: Bool { running != nil }
    /// Bumped when the repo list should take keyboard focus back: after an
    /// action, the actions list that had focus is gone, and nothing else
    /// would claim it.
    var focusRequest = 0
    /// Edit mode: every folder is listed, and choosing one shows or hides
    /// it instead of acting on it.
    var editing = false
    /// The folders left out of the list; edited here, kept in HiddenRepos.
    var hidden = HiddenRepos.load()

    /// Opens the window; set by the view, which has the environment's
    /// action. Valid after the window closes, so an intent can reopen it.
    var openWindow: (() -> Void)?

    init() { reload() }

    /// Re-read the repos and their states, keeping the selection.
    func reload() {
        repos = Repo.all()
        if selection == nil || !visibleRepos.contains(where: { $0.id == selection }) {
            selection = visibleRepos.first?.id
        }
    }

    /// Repos in scope and matching the search, open ones first. In edit
    /// mode, every folder, hidden ones included, in name order.
    var visibleRepos: [Repo] {
        if editing {
            return query.isEmpty ? repos
                : repos.filter { $0.id.localizedCaseInsensitiveContains(query) }
        }
        let inScope = repos.filter { !hidden.contains($0.id) && (scope?.applies(to: $0) ?? true) }
        let matching = query.isEmpty ? inScope
            : inScope.filter { $0.id.localizedCaseInsensitiveContains(query) }
        return matching.filter { $0.state != nil } + matching.filter { $0.state == nil }
    }

    var subtitle: String {
        if editing { return "Choose which repos to show" }
        if let scope { return "\(scope.title) which workspace?" }
        return "Open a workspace"
    }

    /// What a repo row's button says: what choosing that row will do.
    func buttonTitle(for repo: Repo) -> String {
        if editing { return hidden.contains(repo.id) ? "Show" : "Hide" }
        if let scope { return scope.title }
        return repo.state == nil ? WorkspaceAction.setUp.title : "Actions"
    }

    /// Return, or a row's button.
    func choose(_ repo: Repo) {
        guard !busy else { return }
        selection = repo.id
        if editing {
            toggleHidden(repo)
        } else if let scope {
            run(scope, on: repo)
        } else if repo.state == nil {
            run(.setUp, on: repo)
        } else {
            actionSelection = WorkspaceAction.setUp.id
            path = [repo]
        }
    }

    func chooseSelected() {
        if let repo = visibleRepos.first(where: { $0.id == selection }) { choose(repo) }
    }

    func toggleHidden(_ repo: Repo) {
        if hidden.contains(repo.id) { hidden.remove(repo.id) } else { hidden.insert(repo.id) }
        HiddenRepos.save(hidden)
    }

    /// ⌘E, or the toolbar's Edit / Done.
    func toggleEditing() {
        guard !busy else { return }
        editing.toggle()
        scope = nil
        query = ""
        path = []
        if !visibleRepos.contains(where: { $0.id == selection }) {
            selection = visibleRepos.first?.id
        }
        focusRequest += 1
    }

    /// Tab / ⇧Tab through the repos, wrapping.
    func move(_ delta: Int) {
        let list = visibleRepos
        guard !list.isEmpty else { return }
        let index = list.firstIndex { $0.id == selection } ?? -1
        selection = list[(index + delta + list.count) % list.count].id
    }

    func run(_ action: WorkspaceAction, on repo: Repo) {
        guard !busy else { return }
        running = (action, repo.id)
        Task.detached {
            let result = Result { try Launcher.run([action.rawValue, "--repo", repo.id]) }
            await MainActor.run {
                self.running = nil
                switch result {
                case .success: self.finished(action, on: repo)
                case .failure(let error):
                    Notifier.post("\(action.title) \(repo.id) failed",
                                  (error as? Launcher.Failure)?.message ?? "\(error)")
                }
            }
        }
    }

    /// The window stays: back to the whole list, refreshed, the repo just
    /// acted on selected, and a notification saying what happened.
    func finished(_ action: WorkspaceAction, on repo: Repo) {
        scope = nil
        query = ""
        path = []
        selection = repo.id
        reload()
        Notifier.post("\(action.done) \(repo.id)")
        focusRequest += 1
        // Suspend and kill can quit apps, and macOS then makes some other app
        // active, taking the keyboard with it. Set up means to leave you in
        // Rex, so only the other two take trmrdev back to the front.
        if action != .setUp { NSApp.activate() }
    }

    /// Bring the window up, narrowed to an action when one is given.
    func show(scope: WorkspaceAction?) {
        if let scope {
            self.scope = scope
            path = []
            query = ""
        }
        reload()
        openWindow?()
        NSApp.activate()
    }
}

// MARK: - Views

struct PickerView: View {
    @Bindable var model: PickerModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        NavigationStack(path: $model.path) {
            RepoList(model: model)
                .navigationDestination(for: Repo.self) { repo in
                    ActionList(model: model, repo: repo)
                }
        }
        .searchable(text: $model.query, placement: .toolbar, prompt: "Search repos")
        .navigationTitle("trmrdev")
        .navigationSubtitle(model.subtitle)
        .toolbar {
            ToolbarItem {
                // Icon only; the name stays for VoiceOver and the tooltip.
                Button(model.editing ? "Done" : "Edit",
                       systemImage: model.editing ? "checkmark" : "pencil") { model.toggleEditing() }
                    .labelStyle(.iconOnly)
                    .help(model.editing ? "Done (⌘E)" : "Choose which repos to show (⌘E)")
                    .keyboardShortcut("e", modifiers: .command)
                    .disabled(model.busy)
            }
            if model.scope != nil {
                ToolbarItem {
                    Button("Show All") { model.scope = nil; model.reload() }
                }
            }
        }
        .frame(minWidth: 520, minHeight: 380)
        .onAppear {
            model.openWindow = { [openWindow] in openWindow(id: "main") }
        }
        .background(ZoomDisabler())
        .glassWindow()
    }
}

struct RepoList: View {
    @Bindable var model: PickerModel
    @FocusState private var focused: Bool

    var body: some View {
        List(model.visibleRepos, selection: $model.selection) { repo in
            HStack(spacing: 12) {
                Label(repo.id, systemImage: model.editing
                      ? (model.hidden.contains(repo.id) ? "eye.slash" : "eye") : "folder")
                    .font(.title3)
                    // Hidden ones are dimmed, and say so: never by look alone.
                    .opacity(model.editing && model.hidden.contains(repo.id) ? 0.5 : 1)
                Spacer()
                if model.editing {
                    Text(model.hidden.contains(repo.id) ? "hidden" : "shown")
                        .font(.body)
                        .foregroundStyle(.secondary)
                } else if let state = repo.state {
                    // A symbol and a word, never colour alone.
                    Label(state, systemImage: state == "open" ? "play.circle.fill" : "pause.circle.fill")
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
                RowButton(title: model.buttonTitle(for: repo),
                          loading: model.running?.repo == repo.id,
                          disabled: model.busy) { model.choose(repo) }
                    // Show and Hide swap widths; fixed so the column stays put.
                    .frame(minWidth: model.editing ? 80 : nil)
            }
            .imageScale(.large)
            .padding(12)   // the same on all four sides
            .listRowSeparator(.hidden)
            .tag(repo.id)
        }
        .overlay {
            if model.visibleRepos.isEmpty {
                ContentUnavailableView(
                    model.scope.map { "No workspace to \($0.title.lowercased())" } ?? "No repos match",
                    systemImage: "folder")
            }
        }
        .focused($focused)
        .defaultFocus($focused, true)
        .onKeyPress(.return) { model.chooseSelected(); return .handled }
        .onKeyPress(keys: [.tab], phases: .down) { press in
            model.move(press.modifiers.contains(.shift) ? -1 : 1)
            return .handled
        }
        .onKeyPress(.escape) { .handled }
        // Space toggles too, in edit mode, as in any checklist.
        .onKeyPress(.space) {
            guard model.editing else { return .ignored }
            model.chooseSelected()
            return .handled
        }
        // Return in the search field chooses the selected row too.
        .onSubmit(of: .search) { model.chooseSelected() }
        .onAppear { focused = true }
        .onChange(of: model.focusRequest) { focused = true }
        .onChange(of: model.path) { if model.path.isEmpty { focused = true } }
    }
}

struct ActionList: View {
    @Bindable var model: PickerModel
    let repo: Repo
    @FocusState private var focused: Bool

    var body: some View {
        List(WorkspaceAction.offered(for: repo), selection: $model.actionSelection) { action in
            HStack(spacing: 12) {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(action.title).font(.title3)
                        Text(action.detail).font(.body).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: action.symbol)
                }
                Spacer()
                RowButton(title: action.title,
                          loading: model.running?.repo == repo.id && model.running?.action == action,
                          disabled: model.busy) { model.run(action, on: repo) }
            }
            .imageScale(.large)
            .padding(12)   // the same on all four sides
            .listRowSeparator(.hidden)
            .tag(action.id)
        }
        .navigationSubtitle("\(repo.id) is \(repo.state ?? "closed")")
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(.return) {
            if let id = model.actionSelection, let action = WorkspaceAction(rawValue: id) {
                model.run(action, on: repo)
            }
            return .handled
        }
        .onKeyPress(keys: [.tab], phases: .down) { press in
            let actions = WorkspaceAction.offered(for: repo)
            let index = actions.firstIndex { $0.id == model.actionSelection } ?? -1
            let step = press.modifiers.contains(.shift) ? -1 : 1
            model.actionSelection = actions[(index + step + actions.count) % actions.count].id
            return .handled
        }
        .onKeyPress(.delete) {
            if !model.busy { model.path.removeAll() }
            return .handled
        }
        .onKeyPress(.escape) { .handled }
    }
}

/// A row's button: stock .glass, large. While its own action runs, the
/// label gives way to a spinner in the same space, so the row does not move;
/// while any action runs, it is disabled. It never takes keyboard focus.
struct RowButton: View {
    let title: String
    let loading: Bool
    let disabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Text(title).opacity(loading ? 0 : 1)
                if loading { ProgressView().controlSize(.small) }
            }
        }
        .buttonStyle(.glass)
        .controlSize(.large)
        .focusable(false)
        .disabled(disabled)
        .accessibilityLabel(loading ? "\(title), running" : title)
    }
}

/// The one AppKit hook: SwiftUI has no way to keep a window resizable while
/// disabling its green button, so this reaches the window and does that.
private struct ZoomDisabler: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Probe: NSView {
        override func viewDidMoveToWindow() {
            guard let window else { return }
            window.standardWindowButton(.zoomButton)?.isEnabled = false
            window.collectionBehavior.insert(.fullScreenNone)
        }
    }
}
