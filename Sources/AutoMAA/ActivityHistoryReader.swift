import AutoMAAKit
import Darwin
import Foundation

/// Tracks the last history revision observed by this window, including atomic replacements by the runner.
struct ActivityHistoryReader {
    private enum Revision: Equatable {
        case missing
        case file(device: dev_t, inode: ino_t, size: off_t, changeSeconds: Int, changeNanoseconds: Int)

        init(at url: URL) throws {
            var info = stat()
            guard stat(url.path, &info) == 0 else {
                let code = errno
                guard code == ENOENT else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(code)) }
                self = .missing
                return
            }
            self = .file(device: info.st_dev, inode: info.st_ino, size: info.st_size,
                         changeSeconds: info.st_ctimespec.tv_sec, changeNanoseconds: info.st_ctimespec.tv_nsec)
        }
    }

    private var previous: Revision?

    mutating func readChanges(from store: HistoryStore) throws -> [LogEntry]? {
        do {
            let revision = try Revision(at: store.directories.history)
            guard revision != previous else { return nil }
            previous = revision
            return revision == .missing ? [] : try store.readEntries()
        } catch let error as DecodingError {
            // Retry malformed data when the file changes. Transient I/O failures can recover without a new revision.
            throw error
        } catch {
            previous = nil
            throw error
        }
    }
}
