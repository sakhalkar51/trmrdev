// trmrdev's window, in stock SwiftUI: a NavigationStack of Lists with
// selection, and a .searchable toolbar field. Liquid Glass, corners,
// selection highlight, toolbar and back button are all the system's own,
// over a glass window (Glass.swift).
//
// Three levels, the same steps as `trmrdev -nu` in a terminal:
//
//   Where?       This Mac, each known host (used before, or online on the
//                tailnet), and Add Host… to type a new one
//   its repos    a host's are fetched over ssh off the main thread, so an
//                offline host shows why, and never freezes the window
//   actions      for an open or suspended repo: set up again, suspend, kill
//
// A Spotlight Tab action with no repo skips Where?: it lists everything
// known without ssh — this Mac's repos and the remote workspaces open now —
// narrowed to what the action applies to.
//
// The keys the system already gives a List — ↑ ↓, Page Up / Page Down,
// type-to-jump — are left to it. Added on top:
//
//   Return       choose the selected row
//   Backspace    back one level
//   Tab ⇧Tab     move through the rows
//   ⌘E           edit mode, in a repo list: choose which repos to show
//                (Return, Space or the row's button toggles one; ⌘E again
//                or Done to finish)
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

// MARK: - Places

/// Where a workspace runs: this Mac, or a host its panes ssh into.
enum Place: Hashable, Identifiable {
    case local
    case host(String)

    var id: String {
        switch self {
        case .local: "local"
        case .host(let name): "host:\(name)"
        }
    }

    var title: String {
        switch self {
        case .local: "This Mac"
        case .host(let name): name
        }
    }

    var host: String? {
        switch self {
        case .local: nil
        case .host(let name): name
        }
    }
}

/// One screen pushed onto the window's NavigationStack.
enum Route: Hashable {
    case repos(Place)
    case actions(Repo)
}

/// Which list has keyboard focus: the root one (Where?, or a Spotlight-
/// narrowed list), or a pushed one. One value for the whole window, owned
/// by PickerView: with a FocusState per list, the root list kept the focus
/// under every page pushed over it, so keys went to a list no one could see.
enum FocusTarget: Hashable {
    case root
    case route(Route)
}

/// A host's repos, as far as the ssh that lists them has got.
enum RemoteRepos: Equatable {
    case loading
    case loaded([String])
    case failed(String)
}

/// The Where? list's last row, which asks for a new host.
let addHostID = "add-host"

/// What ssh can be given bare; the launcher checks the same.
func isHostName(_ name: String) -> Bool {
    name.range(of: #"^[A-Za-z0-9._@-]+$"#, options: .regularExpression) != nil
}

// MARK: - Model

/// The window's state. One instance, shared with the App Intents, which
/// narrow it or report into it.
@MainActor @Observable
final class PickerModel {
    static let shared = PickerModel()

    /// The action a Spotlight Tab action asked for; nil starts at Where?.
    var scope: WorkspaceAction?
    var query = ""
    /// Every open workspace's state, by Repo.id (remote ones are name@host).
    var states: [String: String] = [:]
    var localRepos: [Repo] = []
    var hosts: [KnownHost] = []
    /// Each host's repos, by host name, fetched when its list is opened.
    var remote: [String: RemoteRepos] = [:]
    var placeSelection: String? = Place.local.id
    var selection: Repo.ID?
    var path: [Route] = []
    var actionSelection: WorkspaceAction.ID?
    /// The action running now, and on which repo: its button shows the
    /// loading state, and every other button waits.
    var running: (action: WorkspaceAction, repo: Repo.ID)?
    var busy: Bool { running != nil }
    /// Bumped when the list on top should take keyboard focus back: after
    /// going back, or an action, nothing else would claim it.
    var focusRequest = 0
    /// Edit mode: every repo of the list is shown, and choosing one shows or
    /// hides it instead of acting on it.
    var editing = false
    /// The repos left out of the lists; edited here, kept in HiddenRepos.
    var hidden = HiddenRepos.load()
    /// Add Host…: whether its alert is up, and what is typed in it.
    var addingHost = false
    var newHost = ""

    /// Opens the window; set by the view, which has the environment's
    /// action. Valid after the window closes, so an intent can reopen it.
    var openWindow: (() -> Void)?

    init() { reload() }

    // MARK: Where things are

    /// The place whose repos are on screen, or would be under the actions
    /// on top; nil at Where?, and in a Spotlight-narrowed list.
    var currentPlace: Place? {
        for route in path.reversed() {
            if case .repos(let place) = route { return place }
        }
        return nil
    }

    /// Is this the screen in front? Only that one takes keyboard focus.
    func isTop(_ route: Route?) -> Bool { path.last == route }

    /// The list that should have keyboard focus: the page in front.
    var topTarget: FocusTarget { path.last.map(FocusTarget.route) ?? .root }

    var places: [Place] {
        let all = [Place.local] + hosts.map { Place.host($0.name) }
        return query.isEmpty || !path.isEmpty ? all
            : all.filter { $0.title.localizedCaseInsensitiveContains(query) }
    }

    func knownHost(_ place: Place) -> KnownHost? {
        hosts.first { $0.name == place.host }
    }

    /// How many workspaces are open (or suspended) on a place.
    func openCount(_ place: Place) -> Int {
        states.keys.filter { id in
            switch place {
            case .local: !id.contains("@")
            case .host(let name): id.hasSuffix("@\(name)")
            }
        }.count
    }

    // MARK: Repos

    /// The repos of a place, or, with none, everything known without ssh.
    func repos(in place: Place?) -> [Repo] {
        switch place {
        case .local?:
            return localRepos
        case .host(let name)?:
            guard case .loaded(let names) = remote[name] else { return [] }
            return names.map { Repo(name: $0, host: name, state: states["\($0)@\(name)"]) }
        case nil:
            return localRepos + Repo.openRemote(states: states)
        }
    }

    /// A list's repos in scope and matching the search, open ones first.
    /// In edit mode, all of them, hidden ones included, in name order.
    func visibleRepos(in place: Place?) -> [Repo] {
        let all = repos(in: place)
        if editing {
            return query.isEmpty ? all
                : all.filter { $0.id.localizedCaseInsensitiveContains(query) }
        }
        let inScope = all.filter { !hidden.contains($0.id) && (scope?.applies(to: $0) ?? true) }
        let matching = query.isEmpty ? inScope
            : inScope.filter { $0.id.localizedCaseInsensitiveContains(query) }
        return matching.filter { $0.state != nil } + matching.filter { $0.state == nil }
    }

    /// Re-read what is open and where, keeping the selection.
    func reload() {
        states = Launcher.states()
        localRepos = Repo.local(states: states)
        loadHosts()
        if let host = currentPlace?.host { loadRepos(on: host) }
        keepSelection()
    }

    func loadHosts() {
        Task.detached {
            let hosts = Launcher.hosts()
            await MainActor.run { self.hosts = hosts }
        }
    }

    /// Fetch a host's repos over ssh, off the main thread. A list already
    /// shown stays up while it refreshes; a failure says why.
    func loadRepos(on host: String) {
        if case .loaded? = remote[host] {} else { remote[host] = .loading }
        Task.detached {
            let result = Result { try Launcher.remoteRepos(host) }
            await MainActor.run {
                switch result {
                case .success(let names):
                    self.remote[host] = .loaded(names)
                    // A host typed into Add Host is remembered once ssh to
                    // it works; list it under Where? from now on.
                    self.loadHosts()
                case .failure(let error):
                    self.remote[host] = .failed((error as? Launcher.Failure)?.message ?? "\(error)")
                }
                self.keepSelection()
            }
        }
    }

    /// Keep the selected repo if the list on screen still has it.
    func keepSelection() {
        let list = visibleRepos(in: currentPlace)
        if selection == nil || !list.contains(where: { $0.id == selection }) {
            selection = list.first?.id
        }
    }

    var subtitle: String {
        if editing { return "Choose which repos to show" }
        if let scope { return "\(scope.title) which workspace?" }
        if let place = currentPlace { return place.title }
        return "Where?"
    }

    /// What a repo row's button says: what choosing that row will do.
    func buttonTitle(for repo: Repo) -> String {
        if editing { return hidden.contains(repo.id) ? "Show" : "Hide" }
        if let scope { return scope.title }
        return repo.state == nil ? WorkspaceAction.setUp.title : "Actions"
    }

    // MARK: Choosing

    /// Return, or a place row's button.
    func choosePlace(_ id: String?) {
        guard !busy, let id else { return }
        placeSelection = id
        if id == addHostID {
            newHost = ""
            addingHost = true
        } else if let place = places.first(where: { $0.id == id }) {
            open(place)
        }
    }

    func open(_ place: Place) {
        placeSelection = place.id
        query = ""
        selection = nil
        path = [.repos(place)]
        if let host = place.host { loadRepos(on: host) }
        keepSelection()
    }

    /// Add Host's Connect: the host's repo list, whose ssh decides whether
    /// the name was any good — and remembers it if it was.
    func addHost() {
        let host = newHost.trimmingCharacters(in: .whitespacesAndNewlines)
        newHost = ""
        guard isHostName(host) else {
            Notifier.post("Not a host name", "\"\(host)\": letters, digits, . _ - and @ only")
            return
        }
        remote[host] = nil
        open(.host(host))
    }

    /// Return, or a repo row's button.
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
            path.append(.actions(repo))
        }
    }

    func chooseSelected(in place: Place?) {
        if let repo = visibleRepos(in: place).first(where: { $0.id == selection }) { choose(repo) }
    }

    /// Backspace, seen by the app's key monitor (AppDelegate) before any
    /// view: true if it went back a level, and the key is spent.
    ///
    /// Not through SwiftUI's onKeyPress, which twice failed here: the Mac's
    /// Backspace key types U+007F, not the U+0008 SwiftUI calls .delete, and
    /// a key press only reaches the list holding focus — which, after a
    /// push, was the hidden one underneath. A monitor sees every key, so
    /// Backspace works on every page whatever holds the focus. It is left
    /// alone while a search has text (it edits it) or a host is being typed.
    func backKey(_ event: NSEvent) -> Bool {
        let backspace: UInt16 = 51   // kVK_Delete: the key marked delete ⌫
        guard event.keyCode == backspace,
              event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                  .subtracting([.capsLock, .numericPad, .function]).isEmpty,
              !addingHost, query.isEmpty, !path.isEmpty, !busy
        else { return false }
        goBack()
        return true
    }

    /// Backspace, or the back button's keyboard twin.
    func goBack() {
        guard !busy, !path.isEmpty else { return }
        path.removeLast()
        if path.isEmpty { query = "" }
        focusRequest += 1
    }

    func toggleHidden(_ repo: Repo) {
        if hidden.contains(repo.id) { hidden.remove(repo.id) } else { hidden.insert(repo.id) }
        HiddenRepos.save(hidden)
    }

    /// Edit mode is about a repo list, so Where? has none.
    var canEdit: Bool { !busy && (scope != nil || currentPlace != nil) }

    /// ⌘E, or the toolbar's Edit / Done.
    func toggleEditing() {
        guard canEdit else { return }
        editing.toggle()
        query = ""
        if case .actions? = path.last { path.removeLast() }
        keepSelection()
        focusRequest += 1
    }

    /// Tab / ⇧Tab through a repo list, wrapping.
    func move(_ delta: Int, in place: Place?) {
        let list = visibleRepos(in: place)
        guard !list.isEmpty else { return }
        let index = list.firstIndex { $0.id == selection } ?? -1
        selection = list[(index + delta + list.count) % list.count].id
    }

    /// Tab / ⇧Tab through Where?, Add Host… included, wrapping.
    func movePlace(_ delta: Int) {
        let ids = places.map(\.id) + [addHostID]
        let index = ids.firstIndex { $0 == placeSelection } ?? -1
        placeSelection = ids[(index + delta + ids.count) % ids.count]
    }

    func run(_ action: WorkspaceAction, on repo: Repo) {
        guard !busy else { return }
        running = (action, repo.id)
        let arguments = [action.rawValue] + repo.arguments
        Task.detached {
            let result = Result { try Launcher.run(arguments) }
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

    /// The window stays: back to the repo's own list, refreshed, the repo
    /// just acted on selected, and a notification saying what happened.
    func finished(_ action: WorkspaceAction, on repo: Repo) {
        scope = nil
        query = ""
        placeSelection = repo.place.id
        path = [.repos(repo.place)]
        selection = repo.id
        reload()
        Notifier.post("\(action.done) \(repo.id)")
        focusRequest += 1
        // The focus stays here, whatever the action did: the launcher brings
        // nothing forward, and quitting an app could still hand the front to
        // some other one.
        NSApp.activate()
    }

    /// Bring the window up at a place's repos, or at Where? with none: what
    /// Spotlight's Workspace action does when a field is left empty.
    func show(place: Place?) {
        scope = nil
        query = ""
        editing = false
        if let place {
            open(place)
        } else {
            path = []
        }
        reload()
        present()
    }

    /// The window, in front. Launched by Spotlight in the background, the
    /// app may never have drawn it, and then there is no openWindow to call:
    /// reopening the app's own bundle shows it, as a click in the Dock does.
    private func present() {
        if let openWindow {
            openWindow()
        } else {
            NSWorkspace.shared.open(Bundle.main.bundleURL)
        }
        NSApp.activate()
    }
}

// MARK: - Views

struct PickerView: View {
    @Bindable var model: PickerModel
    @Environment(\.openWindow) private var openWindow
    @FocusState private var focus: FocusTarget?

    var body: some View {
        NavigationStack(path: $model.path) {
            Group {
                if model.scope != nil {
                    RepoList(model: model, place: nil, focus: $focus)
                } else {
                    PlaceList(model: model, focus: $focus)
                }
            }
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .repos(let place): RepoList(model: model, place: place, focus: $focus)
                case .actions(let repo): ActionList(model: model, repo: repo, focus: $focus)
                }
            }
        }
        // Backspace is handled before SwiftUI sees it: see backKey(_:).
        // A pushed page's list exists only once the push has drawn it, so
        // the focus moves on the next turn of the run loop, not this one.
        .onChange(of: model.path) {
            let target = model.topTarget
            DispatchQueue.main.async { focus = target }
        }
        .onChange(of: model.focusRequest) {
            let target = model.topTarget
            DispatchQueue.main.async { focus = target }
        }
        .searchable(text: $model.query, placement: .toolbar,
                    prompt: model.path.isEmpty && model.scope == nil ? "Search places" : "Search repos")
        .navigationTitle("trmrdev")
        .toolbar {
            ToolbarItem {
                // Icon only; the name stays for VoiceOver and the tooltip.
                Button(model.editing ? "Done" : "Edit",
                       systemImage: model.editing ? "checkmark" : "pencil") { model.toggleEditing() }
                    .labelStyle(.iconOnly)
                    .help(model.editing ? "Done (⌘E)" : "Choose which repos to show (⌘E)")
                    .keyboardShortcut("e", modifiers: .command)
                    .disabled(!model.canEdit && !model.editing)
            }
            if model.scope != nil {
                ToolbarItem {
                    Button("Show All") { model.scope = nil; model.reload() }
                }
            }
        }
        .alert("Add Host", isPresented: $model.addingHost) {
            TextField("maitreyas-mac-mini", text: $model.newHost)
            Button("Connect") { model.addHost() }
                .keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) { model.newHost = "" }
        } message: {
            Text("A Tailscale name, user@host, or an ~/.ssh/config alias. It needs key login: run ssh-copy-id with it once.")
        }
        .frame(minWidth: 520, minHeight: 380)
        .onAppear {
            model.openWindow = { [openWindow] in openWindow(id: "main") }
        }
        .background(ZoomDisabler())
        .glassWindow()
    }
}

/// Where?: this Mac, each known host, and Add Host….
struct PlaceList: View {
    @Bindable var model: PickerModel
    var focus: FocusState<FocusTarget?>.Binding

    var body: some View {
        List(selection: $model.placeSelection) {
            ForEach(model.places) { place in
                HStack(spacing: 12) {
                    Label(place.title, systemImage: place == .local ? "laptopcomputer" : "server.rack")
                        .font(.title3)
                    Spacer()
                    PlaceStatus(model: model, place: place)
                    RowButton(title: "Open", loading: false, disabled: model.busy) {
                        model.choosePlace(place.id)
                    }
                }
                .imageScale(.large)
                .padding(12)   // the same on all four sides
                .listRowSeparator(.hidden)
                .tag(place.id)
            }
            HStack(spacing: 12) {
                Label("Add Host…", systemImage: "plus.circle")
                    .font(.title3)
                Spacer()
                RowButton(title: "Add", loading: false, disabled: model.busy) {
                    model.choosePlace(addHostID)
                }
            }
            .imageScale(.large)
            .padding(12)
            .listRowSeparator(.hidden)
            .tag(addHostID)
        }
        .navigationSubtitle(model.subtitle)
        .focused(focus, equals: .root)
        .defaultFocus(focus, .root)
        .onKeyPress(.return) { model.choosePlace(model.placeSelection); return .handled }
        .onKeyPress(keys: [.tab], phases: .down) { press in
            model.movePlace(press.modifiers.contains(.shift) ? -1 : 1)
            return .handled
        }
        .onKeyPress(.escape) { .handled }
        .onSubmit(of: .search) { model.choosePlace(model.placeSelection) }
        .onAppear { if model.isTop(nil) { focus.wrappedValue = .root } }
    }
}

/// A place's state, as symbols and words, never colour alone: how many
/// workspaces are open there, and for a host whether it is online.
struct PlaceStatus: View {
    let model: PickerModel
    let place: Place

    var body: some View {
        HStack(spacing: 10) {
            let open = model.openCount(place)
            if open > 0 {
                Label("\(open) open", systemImage: "play.circle.fill")
            }
            if let host = model.knownHost(place) {
                if host.online {
                    Label("online", systemImage: "dot.radiowaves.left.and.right")
                } else {
                    Label("used before", systemImage: "clock")
                }
            }
        }
        .font(.body)
        .foregroundStyle(.secondary)
    }
}

/// A place's repos, or, with no place, everything a Spotlight-narrowed
/// action can apply to.
struct RepoList: View {
    @Bindable var model: PickerModel
    let place: Place?
    var focus: FocusState<FocusTarget?>.Binding

    private var route: Route? { place.map(Route.repos) }
    private var target: FocusTarget { route.map(FocusTarget.route) ?? .root }

    var body: some View {
        List(model.visibleRepos(in: place), selection: $model.selection) { repo in
            HStack(spacing: 12) {
                // In a place's list the place is the title; mixed, it is not.
                Label(place == nil ? repo.id : repo.name,
                      systemImage: model.editing
                        ? (model.hidden.contains(repo.id) ? "eye.slash" : "eye")
                        : (repo.host == nil ? "folder" : "network"))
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
        .overlay { emptyState }
        .navigationSubtitle(model.subtitle)
        .focused(focus, equals: target)
        .onKeyPress(.return) { model.chooseSelected(in: place); return .handled }
        .onKeyPress(keys: [.tab], phases: .down) { press in
            model.move(press.modifiers.contains(.shift) ? -1 : 1, in: place)
            return .handled
        }
        .onKeyPress(.escape) { .handled }
        // Space toggles too, in edit mode, as in any checklist.
        .onKeyPress(.space) {
            guard model.editing else { return .ignored }
            model.chooseSelected(in: place)
            return .handled
        }
        // Return in the search field chooses the selected row too.
        .onSubmit(of: .search) { model.chooseSelected(in: place) }
        .onAppear { if model.isTop(route) { focus.wrappedValue = target } }
    }

    /// Why the list is empty: still connecting, the host refused (with the
    /// launcher's fix), or nothing matches.
    @ViewBuilder private var emptyState: some View {
        if let host = place?.host, model.remote[host] == .loading {
            ProgressView("Connecting to \(host)…")
        } else if let host = place?.host, case .failed(let message)? = model.remote[host] {
            ContentUnavailableView {
                Label("Can't reach \(host)", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") { model.loadRepos(on: host) }
                    .buttonStyle(.glass)
            }
        } else if model.visibleRepos(in: place).isEmpty {
            ContentUnavailableView(
                model.scope.map { "No workspace to \($0.title.lowercased())" } ?? "No repos match",
                systemImage: "folder")
        }
    }
}

struct ActionList: View {
    @Bindable var model: PickerModel
    let repo: Repo
    var focus: FocusState<FocusTarget?>.Binding

    private var target: FocusTarget { .route(.actions(repo)) }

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
        .focused(focus, equals: target)
        .onAppear { if model.isTop(.actions(repo)) { focus.wrappedValue = target } }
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
