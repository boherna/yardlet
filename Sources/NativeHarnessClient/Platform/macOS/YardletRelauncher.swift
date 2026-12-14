import Darwin
import Foundation

enum YardletRelauncher {
    @discardableResult
    static func launchReopener(target: URL, processID: Int32) throws -> pid_t {
        try spawnDetached(["/bin/sh", "-c", reopenerScript, "reopen", String(processID), target.path(percentEncoded: false)])
    }

    static let reopenerScript = #"""
    n=0
    while /bin/kill -0 "$1" 2>/dev/null; do
      n=$((n + 1))
      if [ "$n" -gt 600 ]; then exit 1; fi
      /bin/sleep 0.2
    done
    /usr/bin/open "$2"
    """#

    private static func spawnDetached(_ arguments: [String]) throws -> pid_t {
        var attributes: posix_spawnattr_t?
        var actions: posix_spawn_file_actions_t?
        posix_spawnattr_init(&attributes)
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawnattr_destroy(&attributes); posix_spawn_file_actions_destroy(&actions) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        let argv = arguments.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        let status = posix_spawn(&pid, "/bin/sh", &actions, &attributes, argv, environ)
        guard status == 0 else { throw POSIXError(POSIXErrorCode(rawValue: status) ?? .EIO) }
        return pid
    }
}
