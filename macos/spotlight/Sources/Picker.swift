// The picker: a Spotlight-style Liquid Glass panel, keyboard only.
//
//   type      filters the repos
//   ↑ ↓       move
//   Return    choose: a closed repo is set up; an open or suspended one
//             shows its actions (set up again, suspend, kill)
//   Esc       back from the actions, else close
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

    var onDone: () -> Void = {}

    init(scope: WorkspaceAction?) {
        self.scope = scope
        reload()
    }

    func reload() {
        repos = Repo.all()
        selection = 0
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

    /// Esc: back from the actions to the repos, else close.
    func back() {
        guard busy == nil else { return }
        if case .actions = stage {
            stage = .repos
            selection = 0
            failure = nil
        } else {
            onDone()
        }
    }

    func run(_ action: WorkspaceAction, on repo: Repo) {
        busy = "\(action.title) \(repo.id)…"
        failure = nil
        Task.detached {
            let result = Result { try Launcher.run([action.rawValue, "--repo", repo.id]) }
            await MainActor.run {
                self.busy = nil
                switch result {
                case .success: self.onDone()
                case .failure(let error):
                    self.failure = (error as? Launcher.Failure)?.message ?? "\(error)"
                }
            }
        }
    }
}

// MARK: - View

struct PickerView: View {
    @ObservedObject var model: PickerModel
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().opacity(0.4)
            list
            if let failure = model.failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .lineLimit(4)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 12)
            }
        }
        .frame(width: 620)
        .onAppear { searchFocused = true }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 34, height: 34)
            if case .actions = model.stage {
                Text(model.prompt)
                    .font(.title2.weight(.medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                TextField(model.prompt, text: $model.query)
                    .textFieldStyle(.plain)
                    .font(.title2)
                    .focused($searchFocused)
                    .onChange(of: model.query) { model.queryChanged() }
            }
            if let busy = model.busy {
                ProgressView().controlSize(.small)
                Text(busy).font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        // Keys are taken at the panel's top, so they work in both stages.
        .onKeyPress(.upArrow) { model.move(-1); return .handled }
        .onKeyPress(.downArrow) { model.move(1); return .handled }
        .onKeyPress(.return) { model.choose(); return .handled }
        .onKeyPress(.escape) { model.back(); return .handled }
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
                            RepoRow(repo: repo, selected: index == model.selection)
                                .id(index)
                                .onTapGesture { model.selection = index; model.choose() }
                        }
                    case .actions:
                        ForEach(Array(model.visibleActions.enumerated()), id: \.element.id) { index, action in
                            ActionRow(action: action, selected: index == model.selection)
                                .id(index)
                                .onTapGesture { model.selection = index; model.choose() }
                        }
                    }
                }
                .padding(8)
            }
            .frame(height: 340)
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

struct RepoRow: View {
    let repo: Repo
    let selected: Bool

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

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: action.symbol)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(action.title).font(.title3)
                Text(action.detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .contentShape(.rect)
        .modifier(RowBackground(selected: selected))
    }
}

// MARK: - Window

/// A titled panel with its chrome hidden, so it can take key focus for
/// typing, while the whole of it is a Liquid Glass surface.
final class PickerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
final class PickerController {
    static let shared = PickerController()

    private var panel: PickerPanel?
    private var model: PickerModel?
    var onClose: () -> Void = {}

    var isShowing: Bool { panel?.isVisible ?? false }

    /// Show the picker, or re-scope the one already showing: an intent that
    /// arrives while the app's own picker is up narrows it rather than
    /// stacking a second panel.
    func show(scope: WorkspaceAction?) {
        if let model, isShowing {
            model.scope = scope
            model.stage = .repos
            model.query = ""
            model.reload()
            NSApp.activate()
            panel?.makeKeyAndOrderFront(nil)
            return
        }
        let model = PickerModel(scope: scope)
        model.onDone = { [weak self] in self?.close() }

        let hosting = NSHostingView(rootView: PickerView(model: model))
        let glass = NSGlassEffectView()
        glass.cornerRadius = 26
        glass.contentView = hosting

        let panel = PickerPanel(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 420),
            styleMask: [.titled, .fullSizeContentView],
            backing: .buffered, defer: false)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(button)?.isHidden = true
        }
        panel.contentView = glass
        panel.setContentSize(hosting.fittingSize)
        // Where Spotlight sits: centred, a little above the middle.
        if let screen = NSScreen.main?.visibleFrame {
            let size = panel.frame.size
            panel.setFrameOrigin(NSPoint(x: screen.midX - size.width / 2,
                                         y: screen.minY + screen.height * 0.62 - size.height / 2))
        }

        self.panel = panel
        self.model = model
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        panel?.orderOut(nil)
        panel = nil
        model = nil
        onClose()
    }
}
