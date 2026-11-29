// Which folders under ~/dev the app leaves out of its list, chosen in edit
// mode. Kept in the app's own preferences: it is a choice about this app's
// menu, not about the repos, so the launcher and its fzf picker ignore it.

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
