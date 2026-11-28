import Foundation
import CoreServices

/// Watches the library folder with FSEvents and calls `onChange` (debounced)
/// whenever something in it changes, from any app.
public final class FolderWatcher: @unchecked Sendable {
    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "crate.fsevents")
    private let onChange: @Sendable () -> Void
    private var pending: DispatchWorkItem?

    public init(onChange: @escaping @Sendable () -> Void) { self.onChange = onChange }

    public func start(_ folder: URL) {
        stop()
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue().fire()
        }
        stream = FSEventStreamCreate(nil, cb, &ctx, [folder.path] as CFArray,
                                     FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5,
                                     FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer))
        guard let stream else { return }
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
    }

    public func stop() {
        guard let s = stream else { return }
        FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s)
        stream = nil
    }

    private func fire() {
        pending?.cancel()
        let w = DispatchWorkItem { [onChange] in onChange() }
        pending = w
        queue.asyncAfter(deadline: .now() + 1.0, execute: w)
    }

    deinit { stop() }
}
