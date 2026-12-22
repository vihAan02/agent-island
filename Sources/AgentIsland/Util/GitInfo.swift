import Foundation

/// Reads repository facts straight off disk. No `git` process, so it is cheap
/// enough to call whenever a session does something.
enum GitInfo {
    /// Walks up from `path` looking for a `.git` entry.
    static func repositoryRoot(for path: String) -> String? {
        var directory = (path as NSString).standardizingPath
        while directory.count > 1 {
            if FileManager.default.fileExists(atPath: directory + "/.git") { return directory }
            directory = (directory as NSString).deletingLastPathComponent
        }
        return nil
    }

    /// Current branch, or a short SHA when the repository is on a detached head.
    static func branch(for path: String) -> String? {
        guard let root = repositoryRoot(for: path) else { return nil }
        var git = root + "/.git"
        // Worktrees and submodules put a `gitdir:` pointer in a plain `.git` file.
        if let pointer = try? String(contentsOfFile: git, encoding: .utf8), pointer.hasPrefix("gitdir:") {
            let target = pointer.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespacesAndNewlines)
            git = target.hasPrefix("/") ? target : root + "/" + target
        }
        guard let head = try? String(contentsOfFile: git + "/HEAD", encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), !head.isEmpty else { return nil }
        let reference = "ref: refs/heads/"
        return head.hasPrefix(reference) ? String(head.dropFirst(reference.count)) : String(head.prefix(7))
    }
}
