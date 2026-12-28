import CoreServices
import Foundation

@MainActor
final class Watcher {
    private final class Box {
        let action: () -> Void
        init(_ action: @escaping () -> Void) { self.action = action }
    }

    nonisolated(unsafe) private var stream: FSEventStreamRef?

    init(_ path: String, action: @escaping @MainActor () -> Void) {
        let box = Box { MainActor.assumeIsolated(action) }
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passRetained(box).toOpaque(), retain: nil,
            release: { info in info.map { Unmanaged<Box>.fromOpaque($0).release() } }, copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            info.map { Unmanaged<Box>.fromOpaque($0).takeUnretainedValue().action() }
        }
        stream = FSEventStreamCreate(
            nil, callback, &context, [path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone)
        )
        guard let stream else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
