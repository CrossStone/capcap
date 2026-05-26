import AppKit
import CoreImage
import CoreMedia
import CoreVideo
import ScreenCaptureKit

struct ScreenCapturer {
    /// - Parameter excludingWindowNumbers: window numbers (`NSWindow.windowNumber`)
    ///   to omit from the capture — used so capcap's own scroll-capture chrome
    ///   (e.g. the on-screen hint toast) is never baked into a captured frame.
    static func capture(
        rect: CGRect,
        screen: NSScreen,
        excludingWindowNumbers: [CGWindowID] = []
    ) -> NSImage? {
        guard rect.width > 0, rect.height > 0 else { return nil }

        var resultImage: NSImage?
        let semaphore = DispatchSemaphore(value: 0)

        Task {
            do {
                let image = try await captureAsync(
                    rect: rect,
                    screen: screen,
                    excludingWindowNumbers: excludingWindowNumbers
                )
                resultImage = image
            } catch {
                NSLog("capcap: Screen capture failed: \(error)")
            }
            semaphore.signal()
        }

        semaphore.wait()
        return resultImage
    }

    /// Capture one WindowServer window directly, preserving its real alpha
    /// silhouette. This gives window screenshots the exact system corner mask
    /// instead of relying on a guessed radius.
    static func capture(windowID: CGWindowID, pointSize: NSSize? = nil) -> NSImage? {
        var resultImage: NSImage?
        let semaphore = DispatchSemaphore(value: 0)

        Task {
            do {
                resultImage = try await captureWindowAsync(windowID: windowID, pointSize: pointSize)
            } catch {
                NSLog("capcap: Window capture failed: \(error)")
            }
            semaphore.signal()
        }

        semaphore.wait()
        return resultImage
    }

    private static func captureAsync(
        rect: CGRect,
        screen: NSScreen,
        excludingWindowNumbers: [CGWindowID]
    ) async throws -> NSImage? {
        let content = try await SCShareableContent.current
        let excludedWindows = excludingWindowNumbers.isEmpty
            ? []
            : content.windows.filter { excludingWindowNumbers.contains($0.windowID) }

        // Find the matching SCDisplay for this screen
        guard let display = content.displays.first(where: { display in
            display.displayID == screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        }) else {
            // Fallback: use first display
            guard let display = content.displays.first else { return nil }
            return try await captureDisplay(display, rect: rect, excludingWindows: excludedWindows)
        }

        return try await captureDisplay(display, rect: rect, excludingWindows: excludedWindows)
    }

    private static func captureWindowAsync(windowID: CGWindowID, pointSize: NSSize?) async throws -> NSImage? {
        let content = try await SCShareableContent.current
        guard let window = content.windows.first(where: { $0.windowID == windowID }) else {
            return nil
        }

        let filter = SCContentFilter(desktopIndependentWindow: window)

        // SCContentFilter.pointPixelScale and .contentRect are macOS 14+. On
        // older systems we fall back to the window's own frame and the
        // backing scale of whichever NSScreen the window currently lives on.
        let scale: CGFloat
        let contentSize: CGSize
        if #available(macOS 14.0, *) {
            scale = max(CGFloat(filter.pointPixelScale), 1)
            contentSize = filter.contentRect.size
        } else {
            scale = backingScale(forWindowFrame: window.frame)
            contentSize = window.frame.size
        }
        let imageSize = pointSize ?? NSSize(width: contentSize.width, height: contentSize.height)

        let config = SCStreamConfiguration()
        config.width = max(Int(ceil(contentSize.width * scale)), 1)
        config.height = max(Int(ceil(contentSize.height * scale)), 1)
        if #available(macOS 13.0, *) {
            config.capturesAudio = false
        }
        config.showsCursor = false
        // captureResolution / ignoreShadowsSingleWindow / shouldBeOpaque are
        // all macOS 14+. On 12.3–13.x we accept the default behavior.
        if #available(macOS 14.0, *) {
            config.captureResolution = .best
            config.ignoreShadowsSingleWindow = true
            config.shouldBeOpaque = false
        }

        let cgImage = try await captureStillImage(filter: filter, config: config)
        return NSImage(cgImage: cgImage, size: imageSize)
    }

    private static func captureDisplay(
        _ display: SCDisplay,
        rect: CGRect,
        excludingWindows: [SCWindow]
    ) async throws -> NSImage? {
        let filter = SCContentFilter(display: display, excludingWindows: excludingWindows)
        let scale = max(screenScale(for: display), 1)

        // sourceRect must be in the display's local coordinate space (top-left
        // origin of *this* display), not the global CG coordinate space. For
        // extended displays whose CGDisplayBounds origin is non-zero, passing
        // the global rect captures the wrong region (or nothing).
        let displayBounds = CGDisplayBounds(display.displayID)
        let localRect = CGRect(
            x: rect.origin.x - displayBounds.origin.x,
            y: rect.origin.y - displayBounds.origin.y,
            width: rect.width,
            height: rect.height
        )

        let config = SCStreamConfiguration()
        config.sourceRect = localRect
        config.width = max(Int(ceil(rect.width * scale)), 1)
        config.height = max(Int(ceil(rect.height * scale)), 1)
        if #available(macOS 13.0, *) {
            config.capturesAudio = false
        }
        config.showsCursor = false

        let cgImage = try await captureStillImage(filter: filter, config: config)
        return NSImage(cgImage: cgImage, size: NSSize(width: rect.width, height: rect.height))
    }

    /// Crop a region from a pre-captured full-screen CGImage (e.g. from CGDisplayCreateImage).
    static func crop(from snapshot: CGImage, captureRect: CGRect, screen: NSScreen) -> NSImage? {
        guard captureRect.width > 0, captureRect.height > 0 else { return nil }
        guard let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else {
            return nil
        }
        let displayBounds = CGDisplayBounds(displayID)

        // Convert global CG rect to display-local coordinates
        let localRect = CGRect(
            x: captureRect.origin.x - displayBounds.origin.x,
            y: captureRect.origin.y - displayBounds.origin.y,
            width: captureRect.width,
            height: captureRect.height
        )

        // Scale to image pixel coordinates (Retina)
        let scaleX = CGFloat(snapshot.width) / displayBounds.width
        let scaleY = CGFloat(snapshot.height) / displayBounds.height
        let imageRect = CGRect(
            x: localRect.origin.x * scaleX,
            y: localRect.origin.y * scaleY,
            width: localRect.width * scaleX,
            height: localRect.height * scaleY
        )

        guard let cropped = snapshot.cropping(to: imageRect) else { return nil }
        return NSImage(cgImage: cropped, size: NSSize(width: captureRect.width, height: captureRect.height))
    }

    private static func screenScale(for display: SCDisplay) -> CGFloat {
        guard
            let screen = NSScreen.screens.first(where: {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == display.displayID
            })
        else {
            return 2
        }

        return screen.backingScaleFactor
    }

    private static func backingScale(forWindowFrame frame: CGRect) -> CGFloat {
        // Pick whichever NSScreen the window's frame intersects most. Falls
        // back to main, then to 2.0 so Retina is the default if we genuinely
        // can't tell.
        let screens = NSScreen.screens
        let bestMatch = screens
            .map { screen -> (NSScreen, CGFloat) in
                let intersection = screen.frame.intersection(frame)
                let area = intersection.isNull ? 0 : intersection.width * intersection.height
                return (screen, area)
            }
            .max(by: { $0.1 < $1.1 })?.0
        return (bestMatch ?? NSScreen.main)?.backingScaleFactor ?? 2
    }

    /// Capture a single still frame from a content filter.
    ///
    /// On macOS 14+ this uses `SCScreenshotManager`, the dedicated still-image
    /// API. On macOS 12.3–13.x that API does not exist, so we briefly start an
    /// `SCStream`, wait for the first complete frame, and tear the stream
    /// down. The result is identical pixel content; the older path is just
    /// noticeably slower because it pays the cost of stream warm-up.
    private static func captureStillImage(
        filter: SCContentFilter,
        config: SCStreamConfiguration
    ) async throws -> CGImage {
        if #available(macOS 14.0, *) {
            return try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: config
            )
        }
        return try await StreamFirstFrameSnapshot.capture(filter: filter, config: config)
    }
}

/// Helper for the macOS 12.3–13.x still-image fallback. Spins up an SCStream,
/// captures the first sample buffer whose `SCFrameStatus` is `.complete`,
/// converts it to a `CGImage`, and tears the stream back down.
///
/// The class is single-shot: each capture creates a fresh instance.
private final class StreamFirstFrameSnapshot: NSObject, SCStreamOutput, SCStreamDelegate {
    private static let workQueue = DispatchQueue(label: "cn.skyrin.capcap.stream-snapshot")

    private let continuation: CheckedContinuation<CGImage, Error>
    private var stream: SCStream?
    private var didFinish = false

    private init(continuation: CheckedContinuation<CGImage, Error>) {
        self.continuation = continuation
    }

    static func capture(
        filter: SCContentFilter,
        config: SCStreamConfiguration
    ) async throws -> CGImage {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<CGImage, Error>) in
            let snapshot = StreamFirstFrameSnapshot(continuation: continuation)
            do {
                let stream = SCStream(filter: filter, configuration: config, delegate: snapshot)
                try stream.addStreamOutput(snapshot, type: .screen, sampleHandlerQueue: Self.workQueue)
                snapshot.stream = stream
                stream.startCapture { error in
                    if let error {
                        Self.workQueue.async { snapshot.finish(.failure(error)) }
                    }
                }
            } catch {
                Self.workQueue.async { snapshot.finish(.failure(error)) }
            }
        }
    }

    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        // Already on workQueue (sampleHandlerQueue).
        guard type == .screen, !didFinish else { return }
        guard sampleBuffer.isValid else { return }

        // SCStream emits frames whose SCFrameStatus is `.idle`/`.blank`/etc.
        // until something actually changes on screen. We need a `.complete`
        // frame for an accurate snapshot.
        if let attachmentsArray = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let attachments = attachmentsArray.first,
           let statusRawValue = attachments[.status] as? Int,
           let status = SCFrameStatus(rawValue: statusRawValue),
           status != .complete {
            return
        }

        guard let pixelBuffer = sampleBuffer.imageBuffer else { return }
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let context = CIContext(options: nil)
        guard let cgImage = context.createCGImage(ciImage, from: ciImage.extent) else { return }
        finish(.success(cgImage))
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        Self.workQueue.async { self.finish(.failure(error)) }
    }

    /// Resume the continuation exactly once and tear the stream down.
    /// Caller must already be on `workQueue`.
    private func finish(_ result: Result<CGImage, Error>) {
        guard !didFinish else { return }
        didFinish = true
        if let stream {
            stream.stopCapture { _ in }
            self.stream = nil
        }
        continuation.resume(with: result)
    }
}
