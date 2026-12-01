// Read-only probe for the private CoreGraphics Space API used by
// `Sources/Snapping/SpaceBridge.swift`.
//
// Run with:
//   swift Scripts/probes/space_bridge_probe.swift
//
// It prints the displays and Spaces CoreGraphics reports, the active Space and
// which Space each on-screen window belongs to. Nothing is changed. Keep this
// out of the app bundle: it exists to check a new macOS release after the
// private symbols or dictionary keys change.

import CoreGraphics
import Darwin
import Foundation

private typealias MainConnectionFn = @convention(c) () -> Int32
private typealias ActiveSpaceFn = @convention(c) (Int32) -> UInt64
private typealias ManagedDisplaySpacesFn = @convention(c) (Int32) -> Unmanaged<CFArray>?
private typealias SpacesForWindowsFn =
    @convention(c) (Int32, UInt32, CFArray) -> Unmanaged<CFArray>?

let path = "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics"
guard let handle = dlopen(path, RTLD_LAZY) else {
    print("cannot open CoreGraphics")
    exit(1)
}

func symbol<T>(_ name: String, as type: T.Type) -> T? {
    guard let pointer = dlsym(handle, name) else { return nil }
    return unsafeBitCast(pointer, to: type)
}

guard let mainConnection = symbol("CGSMainConnectionID", as: MainConnectionFn.self),
      let activeSpace = symbol("CGSGetActiveSpace", as: ActiveSpaceFn.self),
      let managedDisplaySpaces = symbol("CGSCopyManagedDisplaySpaces",
                                        as: ManagedDisplaySpacesFn.self),
      let spacesForWindows = symbol("CGSCopySpacesForWindows",
                                    as: SpacesForWindowsFn.self)
else {
    print("one or more private Space symbols are missing")
    exit(1)
}

let connection = mainConnection()
print("connection: \(connection)")
print("active Space: \(activeSpace(connection))")

if let displays = managedDisplaySpaces(connection)?.takeRetainedValue()
    as? [[String: Any]] {
    for display in displays {
        print("display: \(display["Display Identifier"] ?? "?")")
        for space in display["Spaces"] as? [[String: Any]] ?? [] {
            let id = space["id64"] ?? space["ManagedSpaceID"] ?? "?"
            print("  Space \(id) type=\(space["type"] ?? "?") uuid=\(space["uuid"] ?? "")")
        }
    }
} else {
    print("CGSCopyManagedDisplaySpaces returned no display list")
}

let windows = (CGWindowListCopyWindowInfo(
    [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
) as? [[String: Any]]) ?? []
print("on-screen windows: \(windows.count)")
for window in windows {
    guard let id = window[kCGWindowNumber as String] as? CGWindowID else { continue }
    let owner = window[kCGWindowOwnerName as String] as? String ?? "?"
    let spaces = spacesForWindows(connection, 0x7, [id] as CFArray)?
        .takeRetainedValue() as? [NSNumber] ?? []
    let mapped = spaces.map { String($0.uint64Value) }.joined(separator: ",")
    print("  #\(id) \(owner): \(mapped.isEmpty ? "unknown Space" : mapped)")
}
