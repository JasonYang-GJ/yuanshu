import AppKit
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers
import VideoToolbox

public struct CapturedFrame: Sendable {
    public let jpegData: Data
    public let imageWidth: Int
    public let imageHeight: Int
    public let displayBounds: CGRect
    public let capturedAt: Date

    public init(jpegData: Data, imageWidth: Int, imageHeight: Int, displayBounds: CGRect, capturedAt: Date) {
        self.jpegData = jpegData
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.displayBounds = displayBounds
        self.capturedAt = capturedAt
    }

    public var base64JPEG: String {
        jpegData.base64EncodedString()
    }

    public var coordinateMapper: DisplayCoordinateMapper {
        DisplayCoordinateMapper(displayBounds: displayBounds)
    }
}

public enum ScreenCaptureError: Error, LocalizedError, Equatable {
    case permissionDenied
    case noDisplayAvailable
    case encodingFailed
    case stoppedByUser

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "未授予「屏幕录制」权限，请在系统设置 → 隐私与安全性 → 屏幕录制中允许元枢。"
        case .noDisplayAvailable:
            return "未找到可捕获的显示器。"
        case .encodingFailed:
            return "屏幕帧压缩失败。"
        case .stoppedByUser:
            return "屏幕捕获已被你从系统菜单停止。"
        }
    }
}

/// One task's worth of screen capture. Created when a task starts, stopped when it ends.
public protocol FrameSession: Sendable {
    func latestFrame() async throws -> CapturedFrame
    /// Captures part of the current display at native resolution (used by the `zoom` action).
    func captureRegion(_ region: NormalizedRect) async throws -> CapturedFrame
    func stop() async
}

public protocol FrameSessionFactory: Sendable {
    func beginSession() -> any FrameSession
}

/// Entry point for ScreenCaptureKit capture. Each task gets its own `LiveCaptureSession`,
/// so a late `stop()` from a cancelled task can never tear down the next task's stream.
public final class ScreenCapturer: FrameSessionFactory {
    public let maxLongEdge: Int
    public let jpegQuality: Double

    public init(maxLongEdge: Int = 1280, jpegQuality: Double = 0.78) {
        self.maxLongEdge = maxLongEdge
        self.jpegQuality = jpegQuality
    }

    public func beginSession() -> any FrameSession {
        LiveCaptureSession(maxLongEdge: maxLongEdge, jpegQuality: jpegQuality)
    }

    public static func scaledDimensions(width: Int, height: Int, maxLongEdge: Int) -> (width: Int, height: Int) {
        guard width > 0, height > 0, maxLongEdge > 0 else { return (1280, 720) }
        let longEdge = max(width, height)
        if longEdge <= maxLongEdge {
            return (width, height)
        }
        let scale = Double(maxLongEdge) / Double(longEdge)
        let scaledW = max(2, Int((Double(width) * scale).rounded()) & ~1)
        let scaledH = max(2, Int((Double(height) * scale).rounded()) & ~1)
        return (scaledW, scaledH)
    }

    static func encodeJPEG(_ image: CGImage, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            data as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality
        ]
        CGImageDestinationAddImage(dest, image, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            return nil
        }
        return data as Data
    }
}

/// Keeps one `SCStream` running and only its newest frame in memory. Frames never touch disk.
/// The stream follows the active display: when it changes, the stream is reopened there.
public actor LiveCaptureSession: FrameSession {
    private struct ActiveStream {
        let displayID: CGDirectDisplayID
        let bounds: CGRect
        let filter: SCContentFilter
        let configuration: SCStreamConfiguration
        let stream: SCStream
        let buffer: LatestFrameBuffer
    }

    private let maxLongEdge: Int
    private let jpegQuality: Double
    private var active: ActiveStream?
    private var encoded: (sequence: UInt64, frame: CapturedFrame)?
    private var isStopped = false
    /// Opening suspends for a while; without this, two callers asking at once would open two streams.
    private let opening = SingleFlight<Void>()

    init(maxLongEdge: Int, jpegQuality: Double) {
        self.maxLongEdge = maxLongEdge
        self.jpegQuality = jpegQuality
    }

    public func latestFrame() async throws -> CapturedFrame {
        let current = try await streamForActiveDisplay()

        if let raw = try await firstAvailableFrame(in: current.buffer) {
            if let encoded, encoded.sequence == raw.sequence {
                return encoded.frame
            }
            var image: CGImage?
            VTCreateCGImageFromCVPixelBuffer(raw.pixelBuffer, options: nil, imageOut: &image)
            guard let image else { throw ScreenCaptureError.encodingFailed }
            let frame = try makeFrame(from: image, bounds: current.bounds, capturedAt: raw.receivedAt)
            encoded = (raw.sequence, frame)
            return frame
        }

        // The stream opened but delivered nothing in time; take a one-off screenshot instead.
        let image = try await SCScreenshotManager.captureImage(
            contentFilter: current.filter,
            configuration: current.configuration
        )
        return try makeFrame(from: image, bounds: current.bounds, capturedAt: Date())
    }

    public func captureRegion(_ region: NormalizedRect) async throws -> CapturedFrame {
        let current = try await streamForActiveDisplay()
        let mapper = DisplayCoordinateMapper(displayBounds: current.bounds)
        let screenRect = mapper.toScreenRect(normalized: region)
        guard screenRect.width >= 1, screenRect.height >= 1 else { throw ScreenCaptureError.encodingFailed }

        let nativeScale = CGFloat(current.filter.pointPixelScale)
        let size = ScreenCapturer.scaledDimensions(
            width: Int(screenRect.width * nativeScale),
            height: Int(screenRect.height * nativeScale),
            maxLongEdge: maxLongEdge
        )
        let config = Self.makeConfiguration(width: size.width, height: size.height)
        config.sourceRect = screenRect.offsetBy(dx: -current.bounds.minX, dy: -current.bounds.minY)
        let image = try await SCScreenshotManager.captureImage(contentFilter: current.filter, configuration: config)
        return try makeFrame(from: image, bounds: screenRect, capturedAt: Date())
    }

    public func stop() async {
        isStopped = true
        await closeActiveStream()
    }

    // MARK: - Stream lifecycle

    private func streamForActiveDisplay() async throws -> ActiveStream {
        if let current = try usableStream() { return current }
        try await opening.run { try await self.reopenStream() }
        guard !isStopped, let active else { throw CancellationError() }
        return active
    }

    /// The running stream, or nil when one has to be opened for the display in use.
    private func usableStream() throws -> ActiveStream? {
        guard !isStopped else { throw CancellationError() }
        guard let active else { return nil }
        if active.buffer.stoppedByUser { throw ScreenCaptureError.stoppedByUser }
        let target = ActiveDisplayResolver.currentDisplayID()
        guard active.displayID == target,
              active.bounds == CGDisplayBounds(target),
              !active.buffer.hasFailed else { return nil }
        return active
    }

    private func reopenStream() async throws {
        // Someone else may have finished opening it just before this run started.
        guard try usableStream() == nil else { return }
        await closeActiveStream()
        try await openStream(on: ActiveDisplayResolver.currentDisplayID())
    }

    private func openStream(on displayID: CGDirectDisplayID) async throws {
        guard CGPreflightScreenCaptureAccess() else {
            throw ScreenCaptureError.permissionDenied
        }

        // Off-screen windows are included so our own app is found even while its windows are hidden.
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
            throw ScreenCaptureError.noDisplayAvailable
        }

        // Leave the island and overlay out of the picture the model sees.
        let ownApps = content.applications.filter { $0.processID == getpid() }
        let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
        let bounds = CGDisplayBounds(display.displayID)
        let size = ScreenCapturer.scaledDimensions(
            width: Int(bounds.width),
            height: Int(bounds.height),
            maxLongEdge: maxLongEdge
        )
        let config = Self.makeConfiguration(width: size.width, height: size.height)

        let buffer = LatestFrameBuffer()
        let stream = SCStream(filter: filter, configuration: config, delegate: buffer)
        try stream.addStreamOutput(buffer, type: .screen, sampleHandlerQueue: buffer.queue)
        try await stream.startCapture()

        // stop() may have run while we were suspended above.
        guard !isStopped else {
            try? await stream.stopCapture()
            buffer.clear()
            throw CancellationError()
        }

        active = ActiveStream(
            displayID: display.displayID,
            bounds: bounds,
            filter: filter,
            configuration: config,
            stream: stream,
            buffer: buffer
        )
    }

    private func closeActiveStream() async {
        guard let closing = active else { return }
        active = nil
        encoded = nil
        closing.buffer.clear()
        try? await closing.stream.stopCapture()
        closing.buffer.clear()
    }

    private func firstAvailableFrame(in buffer: LatestFrameBuffer) async throws -> LatestFrameBuffer.RawFrame? {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while ContinuousClock.now < deadline {
            if isStopped { throw CancellationError() }
            if buffer.stoppedByUser { throw ScreenCaptureError.stoppedByUser }
            if let raw = buffer.latest { return raw }
            if buffer.hasFailed { return nil }
            try await Task.sleep(for: .milliseconds(4))
        }
        return nil
    }

    private func makeFrame(from image: CGImage, bounds: CGRect, capturedAt: Date) throws -> CapturedFrame {
        guard let jpeg = ScreenCapturer.encodeJPEG(image, quality: jpegQuality) else {
            throw ScreenCaptureError.encodingFailed
        }
        return CapturedFrame(
            jpegData: jpeg,
            imageWidth: image.width,
            imageHeight: image.height,
            displayBounds: bounds,
            capturedAt: capturedAt
        )
    }

    private static func makeConfiguration(width: Int, height: Int) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.width = width
        config.height = height
        config.showsCursor = true
        config.capturesAudio = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = CGColorSpace.sRGB
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        // One surface is held by us; the rest keep the stream from stalling.
        config.queueDepth = 4
        return config
    }
}

/// Receives stream callbacks on its own queue and keeps only the most recent complete frame.
/// `@unchecked Sendable`: all mutable state is guarded by `lock`.
private final class LatestFrameBuffer: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    struct RawFrame: @unchecked Sendable {
        let pixelBuffer: CVPixelBuffer
        let sequence: UInt64
        let receivedAt: Date
    }

    let queue = DispatchQueue(label: "com.yuanshu.mac.capture", qos: .userInteractive)
    private let lock = NSLock()
    private var frame: RawFrame?
    private var sequence: UInt64 = 0
    private var failure: (any Error)?

    var latest: RawFrame? { lock.withLock { frame } }
    var hasFailed: Bool { lock.withLock { failure != nil } }
    var stoppedByUser: Bool {
        lock.withLock { (failure as? SCStreamError)?.code == .userStopped }
    }

    func clear() {
        lock.withLock { frame = nil }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        // Idle callbacks carry no image: the previous frame is still what is on screen.
        guard type == .screen,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let rawStatus = attachments.first?[.status] as? Int,
              SCFrameStatus(rawValue: rawStatus) == .complete,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lock.withLock {
            sequence += 1
            frame = RawFrame(pixelBuffer: pixelBuffer, sequence: sequence, receivedAt: Date())
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        lock.withLock {
            failure = error
            frame = nil
        }
    }
}
