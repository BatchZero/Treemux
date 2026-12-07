//
//  ActiveFileChangeMonitor.swift
//  Treemux

import Darwin
import Foundation

/// Lightweight local file change watcher that handles both in-place edits and
/// atomic temp-file + rename replacements (used by editors and AI coding agents).
/// Events are coalesced and debounced on a private queue before invoking
/// `onChange` on the main actor.
@MainActor
final class ActiveFileChangeMonitor {
    private let queue = DispatchQueue(label: "treemux.file-change-monitor", qos: .utility)
    private var fileSource: DispatchSourceFileSystemObject?
    private var dirSource: DispatchSourceFileSystemObject?
    private var debounceWorkItem: DispatchWorkItem?
    private var watchedPath: String?
    private let onChange: @MainActor () -> Void

    /// Coalescing window so rapid multi-write saves (or atomic rename bursts)
    /// trigger a single metadata check / reload.
    private let debounceInterval: TimeInterval

    init(debounceInterval: TimeInterval = 0.25, onChange: @escaping @MainActor () -> Void) {
        self.debounceInterval = debounceInterval
        self.onChange = onChange
    }

    deinit {
        debounceWorkItem?.cancel()
        fileSource?.cancel()
        dirSource?.cancel()
    }

    /// Starts watching `path`. Passing `nil` stops watching. Calling with the
    /// same path is a no-op.
    func watch(path: String?) {
        guard watchedPath != path else { return }
        stop()
        guard let path else { return }
        watchedPath = path
        installSources(for: path)
    }

    func stop() {
        watchedPath = nil
        debounceWorkItem?.cancel()
        debounceWorkItem = nil
        fileSource?.cancel()
        fileSource = nil
        dirSource?.cancel()
        dirSource = nil
    }

    private func installSources(for path: String) {
        let parentPath = (path as NSString).deletingLastPathComponent
        dirSource = makeSource(for: parentPath, mask: [.write, .rename]) { [weak self] in
            self?.scheduleNotification(rebindFile: true)
        }
        fileSource = makeSource(for: path, mask: [.write, .extend, .attrib, .rename, .delete]) { [weak self] in
            self?.scheduleNotification(rebindFile: true)
        }
    }

    private func makeSource(
        for path: String,
        mask: DispatchSource.FileSystemEvent,
        handler: @escaping () -> Void
    ) -> DispatchSourceFileSystemObject? {
        let fd = Darwin.open(path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: mask,
            queue: queue
        )
        source.setEventHandler(handler: handler)
        source.setCancelHandler {
            Darwin.close(fd)
        }
        source.resume()
        return source
    }

    private nonisolated func scheduleNotification(rebindFile: Bool) {
        Task { @MainActor [weak self] in
            guard let self, let path = self.watchedPath else { return }
            self.debounceWorkItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, let currentPath = self.watchedPath, currentPath == path else { return }
                    if rebindFile {
                        self.rebindFileSource(for: currentPath)
                    }
                    self.onChange()
                }
            }
            self.debounceWorkItem = item
            self.queue.asyncAfter(deadline: .now() + self.debounceInterval, execute: item)
        }
    }

    /// Re-attaches the file vnode watcher after atomic rename replacements so
    /// subsequent in-place writes continue firing events.
    private func rebindFileSource(for path: String) {
        fileSource?.cancel()
        fileSource = makeSource(for: path, mask: [.write, .extend, .attrib, .rename, .delete]) { [weak self] in
            self?.scheduleNotification(rebindFile: true)
        }
    }
}
