import Darwin
import Foundation

final class SingleInstance {
    private let fileDescriptor: Int32

    private init(fileDescriptor: Int32) {
        self.fileDescriptor = fileDescriptor
    }

    // Not /tmp: macOS's daily tmp cleaner deleted the lock file there from under the running
    // bar after a few days, and then a second launch wasn't refused.
    static var defaultLockPath: String {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Mikerosoft Taskbar", isDirectory: true)
            .appendingPathComponent("taskbar.lock")
            .path
    }

    static func acquire(path: String = defaultLockPath) -> SingleInstance? {
        try? FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true
        )
        let fd = open(path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR | S_IRGRP | S_IROTH)
        guard fd >= 0 else {
            log("failed to open taskbar lock at \(path)")
            return nil
        }

        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            return nil
        }

        ftruncate(fd, 0)
        let pidText = "\(ProcessInfo.processInfo.processIdentifier)\n"
        _ = pidText.withCString { write(fd, $0, strlen($0)) }
        return SingleInstance(fileDescriptor: fd)
    }

    deinit {
        flock(fileDescriptor, LOCK_UN)
        close(fileDescriptor)
    }
}
