import Foundation
import Testing
@testable import Shibui

private func monitorFixture() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent(".external-monitor-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    return directory
}

@MainActor
private func awaitMonitor(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(4)
    while !condition(), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(condition(), "Expected filesystem notification before timeout")
}

@Test @MainActor func externalMonitorObservesAtomicReplacementDeletionAndRecreation() async throws {
    let directory = try monitorFixture()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("document.txt")
    try Data("initial".utf8).write(to: file)
    let monitor = ExternalFileMonitor()
    defer { monitor.stop() }
    var results: [Result<Data, Error>] = []
    monitor.start(urls: [file, file]) { url, result in
        #expect(url == file)
        results.append(result)
    }
    try await awaitMonitor { results.count == 1 }
    #expect(try results.last?.get() == Data("initial".utf8))
    try Data("atomic".utf8).write(to: file, options: .atomic)
    try await awaitMonitor { (try? results.last?.get()) == Data("atomic".utf8) }
    try Data("in-place".utf8).write(to: file)
    try await awaitMonitor { (try? results.last?.get()) == Data("in-place".utf8) }
    try FileManager.default.removeItem(at: file)
    try await awaitMonitor {
        if case .failure = results.last { return true }
        return false
    }
    try Data([0xff, 0x00]).write(to: file, options: .atomic)
    try await awaitMonitor { (try? results.last?.get()) == Data([0xff, 0x00]) }
}

@Test @MainActor func externalMonitorStopAndRestartDiscardQueuedCallbacks() async throws {
    let directory = try monitorFixture()
    defer { try? FileManager.default.removeItem(at: directory) }
    let first = directory.appendingPathComponent("first.txt")
    let second = directory.appendingPathComponent("second.txt")
    try Data("one".utf8).write(to: first)
    try Data("two".utf8).write(to: second)
    let monitor = ExternalFileMonitor()
    defer { monitor.stop() }
    var staleCallbacks = 0
    monitor.start(urls: [first]) { _, _ in staleCallbacks += 1 }
    monitor.stop()
    var received = 0
    monitor.start(urls: [second]) { _, _ in received += 1 }
    try await awaitMonitor { received == 1 }
    #expect(staleCallbacks == 0)
    try Data("changed".utf8).write(to: second, options: .atomic)
    monitor.stop()
    let countAtStop = received
    try await Task.sleep(for: .milliseconds(250))
    #expect(received == countAtStop)
    #expect(staleCallbacks == 0)
}

@Test @MainActor func externalMonitorRejectsSymlinkAndNonregularAndReportsMissingParent() async throws {
    let directory = try monitorFixture()
    defer { try? FileManager.default.removeItem(at: directory) }
    let target = directory.appendingPathComponent("target.txt")
    try Data("private".utf8).write(to: target)
    let link = directory.appendingPathComponent("link.txt")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    let folder = directory.appendingPathComponent("folder")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let missing = directory.appendingPathComponent("missing/file.txt")
    let monitor = ExternalFileMonitor()
    defer { monitor.stop() }
    var failures: Set<String> = []
    monitor.start(urls: [link, folder, missing]) { url, result in
        switch result {
        case .failure: failures.insert(url.path)
        case .success: Issue.record("Unsafe or inaccessible path unexpectedly read: \(url)")
        }
    }
    try await awaitMonitor { failures == Set([link.path, folder.path, missing.path]) }
}
