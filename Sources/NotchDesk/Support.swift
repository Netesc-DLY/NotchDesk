import AppKit
import ApplicationServices
import Foundation
import OSLog

struct DeskError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

let log = Logger(subsystem: "local.NotchDesk", category: "Desktop")
var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

func checkedCG(_ code: CGError, _ operation: String) throws {
    if code != .success { throw DeskError("\(operation)失败（Quartz \(code.rawValue)）。") }
}

struct Access {
    let recording = CGPreflightScreenCaptureAccess()
    let accessibility = AXIsProcessTrusted()
    var ready: Bool { recording && accessibility }

    @MainActor static func requestScreen() {
        if !CGRequestScreenCaptureAccess() { settings("Privacy_ScreenCapture") }
    }

    @MainActor static func requestAX() {
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        if !AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary) {
            settings("Privacy_Accessibility")
        }
    }

    @MainActor static func settings(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}

extension NSScreen {
    var quartzID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    static func find(_ id: CGDirectDisplayID) -> NSScreen? {
        screens.first { $0.quartzID == id }
    }
}
