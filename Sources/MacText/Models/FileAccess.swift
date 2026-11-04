import Foundation

/// Security-scoped bookmarks so the sandboxed App Store build can reopen
/// files and folders from the previous session.
enum FileAccess {
    private static let defaultsKey = "mactext.securityBookmarks"
    private static let limit = 200

    static func remember(_ url: URL) {
        let url = url.standardizedFileURL
        guard let data = try? url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) else { return }
        var all = stored()
        all[url.path] = data
        if all.count > limit {
            for key in all.keys.prefix(all.count - limit) {
                all.removeValue(forKey: key)
            }
        }
        UserDefaults.standard.set(all, forKey: defaultsKey)
    }

    /// Re-open access to every remembered location for the rest of this run.
    static func restoreAll() {
        var all = stored()
        var changed = false
        for (path, data) in all {
            var stale = false
            guard let url = try? URL(
                resolvingBookmarkData: data,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            ) else {
                all.removeValue(forKey: path)
                changed = true
                continue
            }
            _ = url.startAccessingSecurityScopedResource()
            if stale, let fresh = try? url.bookmarkData(
                options: [.withSecurityScope],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            ) {
                all[path] = fresh
                changed = true
            }
        }
        if changed {
            UserDefaults.standard.set(all, forKey: defaultsKey)
        }
    }

    private static func stored() -> [String: Data] {
        UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: Data] ?? [:]
    }
}
