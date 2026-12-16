import CoreGraphics
import Darwin
import Foundation

/// Synchronous display capture through the obsoleted CoreGraphics API.
/// ScreenCaptureKit remains the fallback when the symbol is unavailable,
/// the environment disables it, or a display cannot be captured.
@MainActor
enum LegacyDisplayCapture {
    struct Target {
        let displayID: CGDirectDisplayID
        let frame: CGRect
    }

    private typealias CreateImage = @convention(c) (CGDirectDisplayID) -> Unmanaged<CGImage>?

    private static let createImage: CreateImage? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGDisplayCreateImage") else {
            return nil
        }
        return unsafeBitCast(symbol, to: CreateImage.self)
    }()

    static var isEnabled: Bool {
        createImage != nil && ProcessInfo.processInfo.environment["ZAFE_DISABLE_LEGACY_CAPTURE"] != "1"
    }

    static func capture(_ targets: [Target]) -> [CGDirectDisplayID: CGImage]? {
        guard isEnabled, !targets.isEmpty else { return nil }
        var images: [CGDirectDisplayID: CGImage] = [:]
        for target in targets {
            guard let createImage,
                  let image = createImage(target.displayID)?.takeRetainedValue(),
                  matches(image, frame: target.frame) else { return nil }
            images[target.displayID] = image
        }
        return images
    }

    static func matches(_ image: CGImage, frame: CGRect) -> Bool {
        guard image.width > 0, image.height > 0, frame.width > 0, frame.height > 0 else { return false }
        let imageRatio = CGFloat(image.width) / CGFloat(image.height)
        let frameRatio = frame.width / frame.height
        return abs(imageRatio - frameRatio) <= 0.02
    }
}
