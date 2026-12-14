import Foundation

enum GitRepositoryRoot {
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
