import Foundation

/// The Git repository a folder is in, found by its `.git` entry, as the Claude app groups its sessions by the
/// repository (`gitAnchors[].gitRoot`) rather than by each session's own folder.
///
/// Hardened fork: imported conversations join their repository's project, so sessions started in a repository's
/// subfolders (`Tofuli/COO`, `Tofuli/CTO`) are listed under one project, as the Claude app lists them. Only the file
/// system is read; Git is not run.
enum GitRepositoryRoot {
    /// The nearest folder at or above `folder` that holds a `.git` entry (a folder, or the file a worktree or a
    /// submodule has). Nil when there is none, or when it is the home folder or above it, so a repository there does
    /// not take in everything.
    static func of(_ folder: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                   exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> URL? {
        let homePath = PathRules.current.path(of: home.standardizedFileURL)
        var current = folder.standardizedFileURL
        while true {
            let path = PathRules.current.path(of: current)
            guard PathRules.current.isStrictlyInside(path, folder: homePath) else { return nil }
            if exists(current.appending(path: ".git").path(percentEncoded: false)) {
                return URL(filePath: path, directoryHint: .isDirectory)
            }
            let parent = current.deletingLastPathComponent().standardizedFileURL
            guard PathRules.current.path(of: parent) != path else { return nil }
            current = parent
        }
    }
}
