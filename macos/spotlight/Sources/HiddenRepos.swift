// Which repos the app leaves out of its lists, chosen in edit mode, by
// Repo.id: a folder name under ~/dev, or name@host for one on a host. Kept
// in the app's own preferences: it is a choice about this app's menu, not
// about the repos, so the launcher and its fzf picker ignore it.

import Foundation

enum HiddenRepos {
    private static let key = "hiddenRepos"

    static func load() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
    }

    static func save(_ hidden: Set<String>) {
        UserDefaults.standard.set(hidden.sorted(), forKey: key)
    }
}
