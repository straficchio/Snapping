import CoreGraphics
import Darwin
import Foundation

/// Non-disruptive Space snapshot through SkyLight's hardware capture.
///
/// `SLSHWCaptureSpace` returns a CFArray whose first item is a full-display
/// CGImage of the Space, including its desktop and windows. It does not change
/// the active Space.
enum SpaceCapture {
    private typealias MainConnectionFn = @convention(c) () -> Int32
    private typealias CaptureSpaceFn =
        @convention(c) (Int32, UInt64, UInt32) -> Unmanaged<CFArray>?

    private static let skyLight = dlopen(
        "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)

    private static func symbol<T>(_ name: String, as type: T.Type) -> T? {
        guard let skyLight, let pointer = dlsym(skyLight, name) else { return nil }
        return unsafeBitCast(pointer, to: type)
    }

    private static let connection = symbol("SLSMainConnectionID",
                                           as: MainConnectionFn.self)?()
    private static let captureSpace = symbol("SLSHWCaptureSpace", as: CaptureSpaceFn.self)

    static var isAvailable: Bool {
        connection != nil && captureSpace != nil
    }

    /// Returns a downscaled CGImage of the Space, or nil when capture is
    /// unavailable or Screen Recording permission is missing.
    static func thumbnail(for spaceID: UInt64, maxWidth: CGFloat = 420) -> CGImage? {
        guard CGPreflightScreenCaptureAccess() else { return nil }
        guard let connection, let captureSpace,
              let array = captureSpace(connection, spaceID, 0)?.takeRetainedValue(),
              CFArrayGetCount(array) > 0,
              let pointer = CFArrayGetValueAtIndex(array, 0)
        else { return nil }

        let object = unsafeBitCast(pointer, to: CFTypeRef.self)
        guard CFGetTypeID(object) == CGImage.typeID else { return nil }
        let source = unsafeBitCast(object, to: CGImage.self)
        guard source.width > 0, source.height > 0 else { return nil }

        let scale = min(1, maxWidth / CGFloat(source.width))
        let width = max(1, Int((CGFloat(source.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(source.height) * scale).rounded()))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}
