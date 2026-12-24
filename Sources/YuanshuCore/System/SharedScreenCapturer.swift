import Foundation

/// Hands out leases on a single capture session, so a voice conversation and the task it started
/// watch the screen through one `SCStream`. The stream closes when the last lease is returned.
///
/// `@unchecked Sendable`: mutable state sits behind `lock`.
public final class SharedScreenCapturer: FrameSessionFactory, @unchecked Sendable {
    private struct Current {
        let session: any FrameSession
        let id: Int
        var leases: Int
    }

    private let source: any FrameSessionFactory
    private let lock = NSLock()
    private var current: Current?
    private var lastID = 0

    public init(source: any FrameSessionFactory = ScreenCapturer()) {
        self.source = source
    }

    public func beginSession() -> any FrameSession {
        lock.withLock {
            var shared: Current
            if let current {
                shared = current
            } else {
                lastID += 1
                shared = Current(session: source.beginSession(), id: lastID, leases: 0)
            }
            shared.leases += 1
            current = shared
            return Lease(owner: self, session: shared.session, id: shared.id)
        }
    }

    /// Returns true when the caller held the last lease and has to stop the session.
    fileprivate func release(_ id: Int) -> Bool {
        lock.withLock {
            // A retired session has no other users worth waiting for: all it does is fail.
            guard current?.id == id else { return true }
            current?.leases -= 1
            guard current?.leases == 0 else { return false }
            current = nil
            return true
        }
    }

    /// The user stopped this capture from the menu bar. It stays dead for whoever is using it, but
    /// a task the user starts afterwards gets a working one.
    fileprivate func retire(_ id: Int) {
        lock.withLock { if current?.id == id { current = nil } }
    }

    private actor Lease: FrameSession {
        private let owner: SharedScreenCapturer
        private let session: any FrameSession
        private let id: Int
        private var isStopped = false

        init(owner: SharedScreenCapturer, session: any FrameSession, id: Int) {
            self.owner = owner
            self.session = session
            self.id = id
        }

        func latestFrame() async throws -> CapturedFrame {
            try await use { try await $0.latestFrame() }
        }

        func captureRegion(_ region: NormalizedRect) async throws -> CapturedFrame {
            try await use { try await $0.captureRegion(region) }
        }

        func stop() async {
            guard !isStopped else { return }
            isStopped = true
            if owner.release(id) { await session.stop() }
        }

        private func use(_ body: @Sendable (any FrameSession) async throws -> CapturedFrame) async throws -> CapturedFrame {
            guard !isStopped else { throw CancellationError() }
            do {
                let frame = try await body(session)
                if isStopped { throw CancellationError() }
                return frame
            } catch ScreenCaptureError.stoppedByUser {
                owner.retire(id)
                throw ScreenCaptureError.stoppedByUser
            }
        }
    }
}

/// Lets concurrent callers share one run of an expensive operation instead of each starting their own.
public actor SingleFlight<Value: Sendable> {
    private var running: Task<Value, any Error>?

    public init() {}

    public func run(_ operation: @escaping @Sendable () async throws -> Value) async throws -> Value {
        if let running { return try await running.value }
        // Unstructured on purpose: one caller being cancelled must not fail the others.
        let task = Task { try await operation() }
        running = task
        defer { running = nil }
        return try await task.value
    }
}
