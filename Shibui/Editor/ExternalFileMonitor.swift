import Foundation
import Darwin

/// Watches only the supplied files' parent directories. `start` also delivers an initial
/// snapshot (or error); subsequent notifications suppress identical data/error states.
@MainActor
final class ExternalFileMonitor {
    private let queue = DispatchQueue(label: "Shibui.ExternalFileMonitor", qos: .utility)
    private var worker: Worker?
    private var generation = UUID()

    func start(urls: [URL], onChange: @escaping @MainActor (URL, Result<Data, Error>) -> Void) {
        stop()
        let token = generation
        let worker = Worker(urls: urls, queue: queue) { [weak self] url, result in
            Task { @MainActor [weak self] in
                guard let self, self.generation == token else { return }
                onChange(url, result)
            }
        }
        self.worker = worker
        queue.async { worker.start() }
    }

    func stop() {
        generation = UUID()
        worker?.cancel()
        worker = nil
    }

    deinit { worker?.cancel() }
}

// All mutable state except cancellation is confined to the serial utility queue.
private final class Worker: @unchecked Sendable {
    private struct Watch {
        let source: DispatchSourceFileSystemObject
        let urls: [URL]
        let descriptor: Int32
    }
    private enum Snapshot: Equatable {
        case data(Data)
        case failure(Int32)
    }
    private let urls: [URL]
    private let queue: DispatchQueue
    private let deliver: @Sendable (URL, Result<Data, Error>) -> Void
    private let lock = NSLock()
    private var cancelled = false
    private var watches: [URL: Watch] = [:]
    private var fileSources: [URL: DispatchSourceFileSystemObject] = [:]
    private var snapshots: [URL: Snapshot] = [:]
    private var pending: Set<URL> = []
    private var scheduled = false

    init(urls: [URL], queue: DispatchQueue,
         deliver: @escaping @Sendable (URL, Result<Data, Error>) -> Void) {
        self.urls = Array(Set(urls.map { $0.standardizedFileURL }))
        self.queue = queue
        self.deliver = deliver
    }

    private var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() {
        lock.withLock { cancelled = true }
        queue.async { [self] in
            for watch in watches.values { watch.source.cancel() }
            watches.removeAll()
            for source in fileSources.values { source.cancel() }
            fileSources.removeAll()
            snapshots.removeAll()
            pending.removeAll()
        }
    }

    func start() {
        guard !isCancelled else { return }
        let groups = Dictionary(grouping: urls, by: { $0.deletingLastPathComponent() })
        for (directory, files) in groups {
            guard !isCancelled else { return }
            let fd = directory.isFileURL
                ? open(directory.path, O_EVTONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) : -1
            guard fd >= 0 else {
                let code = directory.isFileURL ? errno : EINVAL
                for file in files { publish(.failure(code), for: file) }
                continue
            }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .extend, .attrib, .link, .rename, .delete, .revoke], queue: queue)
            source.setCancelHandler { close(fd) }
            source.setEventHandler { [weak self, weak source] in
                guard let self, let source, !self.isCancelled else { return }
                if !source.data.intersection([.rename, .delete, .revoke]).isEmpty {
                    self.watches.removeValue(forKey: directory)
                    self.pending.remove(directory)
                    source.cancel()
                    for file in files {
                        self.fileSources.removeValue(forKey: file)?.cancel()
                        self.publish(.failure(ENOENT), for: file)
                    }
                } else {
                    self.schedule(directory)
                }
            }
            watches[directory] = Watch(source: source, urls: files, descriptor: fd)
            source.resume()
            schedule(directory)
        }
    }

    private func schedule(_ directory: URL) {
        pending.insert(directory)
        guard !scheduled else { return }
        scheduled = true
        queue.asyncAfter(deadline: .now() + .milliseconds(60)) { [self] in
            scheduled = false
            let directories = pending
            pending.removeAll()
            for directory in directories {
                guard !isCancelled else { return }
                guard let watch = watches[directory] else { continue }
                for file in watch.urls {
                    guard !isCancelled else { return }
                    publish(read(file, relativeTo: watch.descriptor), for: file)
                }
            }
        }
    }

    private func read(_ url: URL, relativeTo directory: Int32) -> Snapshot {
        fileSources.removeValue(forKey: url)?.cancel()
        // Pin the directory and reject a final symlink atomically. NONBLOCK keeps a
        // replacement FIFO from blocking before fstat can reject it.
        let fd = openat(directory, url.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return .failure(errno) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { return .failure(errno) }
        guard info.st_mode & S_IFMT == S_IFREG else { return .failure(EINVAL) }
        let watchFD = dup(fd)
        guard watchFD >= 0 else { return .failure(errno) }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: watchFD, eventMask: [.write, .extend, .attrib, .delete, .rename, .revoke], queue: queue)
        source.setCancelHandler { close(watchFD) }
        source.setEventHandler { [weak self] in
            guard let self, !self.isCancelled else { return }
            self.schedule(url.deletingLastPathComponent())
        }
        fileSources[url] = source
        source.resume()
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while !isCancelled {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count == 0 { return .data(data) }
            if count < 0 {
                if errno == EINTR { continue }
                return .failure(errno)
            }
            data.append(contentsOf: buffer.prefix(count))
        }
        return .failure(ECANCELED)
    }

    private func publish(_ snapshot: Snapshot, for url: URL) {
        guard !isCancelled, snapshots[url] != snapshot else { return }
        snapshots[url] = snapshot
        switch snapshot {
        case .data(let data): deliver(url, .success(data))
        case .failure(let code):
            deliver(url, .failure(NSError(domain: NSPOSIXErrorDomain, code: Int(code),
                                         userInfo: [NSFilePathErrorKey: url.path])))
        }
    }
}
