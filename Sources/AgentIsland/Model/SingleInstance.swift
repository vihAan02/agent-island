import Darwin
import Foundation

/// Keeps a single copy of the app running.
///
/// Two copies would fight over the hook socket, and the island would show every
/// circle twice. The lock is held for the lifetime of the process and released by
/// the kernel when it exits.
enum SingleInstance {
    static func acquire() -> Bool {
        IslandPaths.ensureDirectory(IslandPaths.supportDirectory)
        // Left open on purpose. A file that cannot be locked lets the app run anyway.
        let lock = open(IslandPaths.supportDirectory + "/instance.lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        return lock < 0 || flock(lock, LOCK_EX | LOCK_NB) == 0
    }
}
