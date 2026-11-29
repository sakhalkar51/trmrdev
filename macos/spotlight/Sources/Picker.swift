// The picker: trmrdev's window, a Liquid Glass list driven from the keyboard.
// It is an ordinary app window — Dock icon, menu bar, resizable — and stays
// open after an action, refreshed, until it is closed.
//
//   type            filters the repos
//   ↑ ↓, Tab ⇧Tab   move; Page Up / Page Down jump
//   Return          choose: a closed repo is set up; an open or suspended
//                   one shows its actions (set up again, suspend, kill)
//   Backspace       back from the actions to the repos (on the repos it
//                   edits the search, as anywhere)
//   ⌘W / ⌘Q         close the window / quit, from the menu bar; Esc does
//                   nothing
//
// With the mouse, clicking a row only selects it; each row's button is what
// acts, through the same choose() as Return.
//
// Every key works at every step: the search field has focus on the repos,
// the panel itself on the actions, and both route keys to the same model.
//
// Opened two ways: by opening the app (every repo, then its actions), and by
// a Spotlight Tab action that came without a repo (only the repos that action
// applies to, then straight to the action). Every action is `trmrdev.py` with
// flags, run through Launcher; nothing here knows how a workspace is built.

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

    var detail: String {
        switch self {
        case .setUp: "Open it, or put back what is closed, or resume it"
        case .suspend: "Stop servers and apps, keep the Rex session"
        case .kill: "End the Rex session with every tab in it"
        }
    }

    /// What the confirmation line says once the action is done.
    var done: String {
        switch self {
        case .setUp: "Set up"
        case .suspend: "Suspended"
        case .kill: "Killed"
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

    /// The actions offered for a repo in the full picker.
    static func offered(for repo: Repo) -> [WorkspaceAction] {
        switch repo.state {
        case "open": [.setUp, .suspend, .kill]
        case "suspended": [.setUp, .kill]
        default: [.setUp]
        }
    }
}

// MARK: - Model

@MainActor
final class PickerModel: ObservableObject {
    enum Stage: Equatable {
        case repos
        case actions(Repo)
    }

    /// The action a Spotlight Tab action asked for; nil for the full picker.
    @Published var scope: WorkspaceAction?
    @Published var stage: Stage = .repos
    @Published var query = ""
    @Published var selection = 0
    @Published var repos: [Repo] = []
    @Published var busy: String?
    @Published var failure: String?
    /// The last action that finished, shown until the next one starts.
    @Published var status: String?

    init(scope: WorkspaceAction?) {
        self.scope = scope
        reload()
    }

    /// Re-read the repos and their states, keeping the selected repo
    /// selected when it is still listed.
    func reload() {
        let selected = stage == .repos && selection < visibleRepos.count
            ? visibleRepos[selection].id : nil
        repos = Repo.all()
        selection = selected.flatMap { id in visibleRepos.firstIndex { $0.id == id } } ?? 0
    }

    /// Repos in the current scope and matching the query, open ones first.
    var visibleRepos: [Repo] {
        let inScope = repos.filter { scope?.applies(to: $0) ?? true }
        let matching = query.isEmpty ? inScope : inScope.filter {
            $0.id.localizedCaseInsensitiveContains(query)
        }
        return matching.filter { $0.state != nil } + matching.filter { $0.state == nil }
    }

    var visibleActions: [WorkspaceAction] {
        guard case .actions(let repo) = stage else { return [] }
        return WorkspaceAction.offered(for: repo)
    }

    var rowCount: Int {
        stage == .repos ? visibleRepos.count : visibleActions.count
    }

    var prompt: String {
        switch (stage, scope) {
        case (.actions(let repo), _):
            "\(repo.id) is \(repo.state ?? "closed")"
        case (.repos, .some(let action)):
            "\(action.title) which workspace?"
        case (.repos, nil):
            "Open a workspace"
        }
    }

    func move(_ delta: Int) {
        guard rowCount > 0 else { return }
        selection = (selection + delta + rowCount) % rowCount
    }

    func queryChanged() { selection = 0 }

    /// What a repo row's button says: what choosing that row will do.
    func buttonTitle(for repo: Repo) -> String {
        if let scope { return scope.title }
        return repo.state == nil ? WorkspaceAction.setUp.title : "Actions"
    }

    /// A row's button: select that row, then choose it — the same path as
    /// Return, so a click and a key can never do different things.
    func choose(at index: Int) {
        selection = index
        choose()
    }

    func choose() {
        guard busy == nil, rowCount > 0 else { return }
        let index = min(selection, rowCount - 1)
        switch stage {
        case .repos:
            let repo = visibleRepos[index]
            if let scope {
                run(scope, on: repo)
            } else if repo.state == nil {
                run(.setUp, on: repo)
            } else {
                stage = .actions(repo)
                selection = 0
            }
        case .actions(let repo):
            run(visibleActions[index], on: repo)
        }
    }

    /// Backspace on the actions: back to the repos. True when it went back,
    /// so on the repos the key is left to the search field.
    func back() -> Bool {
        guard busy == nil, case .actions = stage else { return false }
        stage = .repos
        selection = 0
        failure = nil
        return true
    }

    func run(_ action: WorkspaceAction, on repo: Repo) {
        busy = "\(action.title) \(repo.id)…"
        failure = nil
        status = nil
        Task.detached {
            let result = Result { try Launcher.run([action.rawValue, "--repo", repo.id]) }
            await MainActor.run {
                self.busy = nil
                switch result {
                case .success: self.finished(action, on: repo)
                case .failure(let error):
                    self.failure = (error as? Launcher.Failure)?.message ?? "\(error)"
                }
            }
        }
    }

    /// The window stays: back to the whole list, its states refreshed, with
    /// the repo just acted on still selected and a line saying what happened.
    func finished(_ action: WorkspaceAction, on repo: Repo) {
        scope = nil
        stage = .repos
        query = ""
        reload()
        selection = visibleRepos.firstIndex { $0.id == repo.id } ?? 0
        status = "\(action.done) \(repo.id)"
    }
}

// MARK: - View

struct PickerView: View {
    @ObservedObject var model: PickerModel

    private enum Focus { case search, panel }
    @FocusState private var focus: Focus?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().opacity(0.4)
            list
            if let status = model.status {
                Label(status, systemImage: "checkmark.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 12)
            }
            if let failure = model.failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .lineLimit(4)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 12)
            }
        }
        .frame(minWidth: 520, idealWidth: 620, minHeight: 380, idealHeight: 460)
        // The panel itself takes focus when there is no search field, so the
        // keys reach the model at every step.
        .focusable()
        .focusEffectDisabled()
        .focused($focus, equals: .panel)
        .onKeyPress(phases: .down) { press in handle(press) }
        .onAppear { focus = .search }
        .onChange(of: model.stage) {
            focus = model.stage == .repos ? .search : .panel
        }
    }

    /// One place for every key, whichever view has focus.
    private func handle(_ press: KeyPress) -> KeyPress.Result {
        // ⌘ keys belong to the menu bar: Close Window, Quit, Copy, Paste…
        if press.modifiers.contains(.command) { return .ignored }
        switch press.key {
        case .upArrow: model.move(-1)
        case .downArrow: model.move(1)
        case .tab: model.move(press.modifiers.contains(.shift) ? -1 : 1)
        case .pageUp: model.move(-6)
        case .pageDown: model.move(6)
        case .return: model.choose()
        case .delete: return model.back() ? .handled : .ignored
        // Esc is swallowed on purpose: it closes nothing, and the field must
        // not take it either.
        case .escape: break
        default: return .ignored
        }
        return .handled
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 28, height: 28)
            if case .actions = model.stage {
                Text(model.prompt)
                    .font(.title2.weight(.medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                TextField(model.prompt, text: $model.query)
                    .textFieldStyle(.plain)
                    .font(.title2)
                    .focused($focus, equals: .search)
                    // The field would take these itself (cursor moves, focus
                    // change, end editing); they belong to the list.
                    .onKeyPress(phases: .down) { press in handle(press) }
                    .onChange(of: model.query) { model.queryChanged() }
            }
            if let busy = model.busy {
                ProgressView().controlSize(.small)
                Text(busy).font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(.leading, titleBarLeading)
        .padding(.trailing, 18)
        .frame(height: titleBarHeight)
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    switch model.stage {
                    case .repos:
                        if model.visibleRepos.isEmpty {
                            Text(model.scope == nil ? "No repos match." : "No workspace to \(model.scope!.title.lowercased()).")
                                .foregroundStyle(.secondary)
                                .padding(18)
                        }
                        ForEach(Array(model.visibleRepos.enumerated()), id: \.element.id) { index, repo in
                            RepoRow(repo: repo, selected: index == model.selection,
                                    button: model.buttonTitle(for: repo),
                                    busy: model.busy != nil) { model.choose(at: index) }
                                .id(index)
                                // A click on the row only selects it; its button acts.
                                .onTapGesture { model.selection = index }
                        }
                    case .actions:
                        ForEach(Array(model.visibleActions.enumerated()), id: \.element.id) { index, action in
                            ActionRow(action: action, selected: index == model.selection,
                                      busy: model.busy != nil) { model.choose(at: index) }
                                .id(index)
                                .onTapGesture { model.selection = index }
                        }
                    }
                }
                .padding(8)
            }
            .frame(maxHeight: .infinity)
            .onChange(of: model.selection) { proxy.scrollTo(model.selection) }
        }
    }
}

/// A selected row is a tinted glass capsule; the rest are plain.
private struct RowBackground: ViewModifier {
    let selected: Bool
    func body(content: Content) -> some View {
        if selected {
            content.glassEffect(.regular.tint(.accentColor.opacity(0.35)).interactive(),
                                in: .rect(cornerRadius: 12))
        } else {
            content
        }
    }
}

/// The one control in a row: a Liquid Glass button. It never takes keyboard
/// focus, so the keys keep going to the picker's own handler.
private struct RowButton: View {
    let title: String
    let disabled: Bool
    let action: () -> Void

    var body: some View {
        Button(title, action: action)
            .buttonStyle(.glass)
            .controlSize(.regular)
            .focusable(false)
            .disabled(disabled)
    }
}

struct RepoRow: View {
    let repo: Repo
    let selected: Bool
    let button: String
    let busy: Bool
    let act: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "folder")
                .foregroundStyle(.secondary)
                .frame(width: 22)
            Text(repo.id).font(.title3)
            Spacer()
            // A symbol and a word, never colour alone.
            if let state = repo.state {
                Label(state, systemImage: state == "open" ? "play.circle.fill" : "pause.circle.fill")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            RowButton(title: button, disabled: busy, action: act)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .contentShape(.rect)
        .modifier(RowBackground(selected: selected))
    }
}

struct ActionRow: View {
    let action: WorkspaceAction
    let selected: Bool
    let busy: Bool
    let act: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: action.symbol)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(action.title).font(.title3)
                Text(action.detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            RowButton(title: action.title, disabled: busy, action: act)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .contentShape(.rect)
        .modifier(RowBackground(selected: selected))
    }
}

// MARK: - Window

/// The title bar is put to use: the content runs up under it, and the top
/// row — icon and search field — sits in the strip beside the window
/// buttons, instead of below an empty band. A unified toolbar makes the bar
/// 52 points tall with the buttons centred; the row is laid out to match.
let titleBarHeight: CGFloat = 52
/// Room for the three window buttons on the left of the title bar.
let titleBarLeading: CGFloat = 84

@MainActor
final class PickerController: NSObject, NSWindowDelegate {
    static let shared = PickerController()

    private var window: NSWindow?
    private var model: PickerModel?

    var isShowing: Bool { window?.isVisible ?? false }

    /// Bring the window up. With a scope — a Spotlight Tab action that came
    /// without a repo — narrow the list to that action; without one, keep
    /// what the window was showing and refresh it. One window, ever.
    func show(scope: WorkspaceAction?) {
        let (window, model) = existingOrNew()
        if let scope {
            model.scope = scope
            model.stage = .repos
            model.query = ""
            model.status = nil
        }
        model.reload()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    /// An action that ran outside the window (a Tab action with its repo):
    /// show what it did.
    func finished(_ action: WorkspaceAction, on repo: Repo) {
        let (window, model) = existingOrNew()
        model.finished(action, on: repo)
        window.makeKeyAndOrderFront(nil)
    }

    private func existingOrNew() -> (NSWindow, PickerModel) {
        if let window, let model { return (window, model) }

        let model = PickerModel(scope: nil)
        let hosting = NSHostingView(rootView: PickerView(model: model))
        // The content runs under the title bar; the top row fills it.
        hosting.safeAreaRegions = []
        let glass = NSGlassEffectView()
        glass.cornerRadius = 26
        glass.contentView = hosting

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 460),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = "trmrdev"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbar = NSToolbar(identifier: "trmrdev.window")
        window.toolbarStyle = .unified
        window.isMovableByWindowBackground = true
        // Close and minimise work; the green button is shown but disabled:
        // no zoom and no full screen. Dragging an edge still resizes it.
        window.standardWindowButton(.zoomButton)?.isEnabled = false
        window.collectionBehavior = [.fullScreenNone]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = glass
        window.contentMinSize = NSSize(width: 520, height: 380)
        // Closing keeps the window for the next show, like any app's.
        window.isReleasedWhenClosed = false
        window.delegate = self
        // Remember where it was put and how big; centre it the first time.
        if !window.setFrameUsingName("trmrdev.main") { window.center() }
        window.setFrameAutosaveName("trmrdev.main")

        self.window = window
        self.model = model
        return (window, model)
    }
}
