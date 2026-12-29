import ApplicationServices
import Foundation
#if SWIFT_PACKAGE
import DeskCore
#endif

/// 绑定在主线程的 session tap。注册阶段只透传，首帧上屏后才启用边界。
@MainActor
final class PointerFence {
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var boundary: PointerBoundary?
    private let failure: (String) -> Void
    var moved: (() -> Void)?
    var pointerUpdated: ((CGPoint) -> Void)?

    init(failure: @escaping (String) -> Void) { self.failure = failure }

    func install() throws {
        let types: [CGEventType] = [.mouseMoved, .leftMouseDragged, .rightMouseDragged,
                                    .otherMouseDragged, .leftMouseDown, .rightMouseDown,
                                    .otherMouseDown, .leftMouseUp, .rightMouseUp, .otherMouseUp,
                                    .scrollWheel]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                    options: .defaultTap, eventsOfInterest: mask,
                                    callback: { _, type, event, opaque in
            guard let opaque else { return Unmanaged.passUnretained(event) }
            let owner = Unmanaged<PointerFence>.fromOpaque(opaque).takeUnretainedValue()
            return MainActor.assumeIsolated { owner.handle(type, event) }
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let tap, let loop = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            if let tap { CFMachPortInvalidate(tap) }
            throw DeskError("无法创建鼠标事件监视器。请确认辅助功能权限，若系统另有提示，请在“输入监控”中允许 NotchDesk，退出后重开。")
        }
        port = tap
        source = loop
        CFRunLoopAddSource(CFRunLoopGetMain(), loop, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        guard CGEvent.tapIsEnabled(tap: tap) else {
            remove()
            throw DeskError("系统拒绝启用鼠标边界保护。")
        }
    }

    func arm(_ rect: CGRect, initial: CGPoint) throws {
        guard let port, CGEvent.tapIsEnabled(tap: port), !rect.isEmpty else {
            throw DeskError("鼠标边界尚未就绪。")
        }
        let gate = PointerBoundary(rect: rect, initial: initial)
        boundary = gate
        try checkedCG(CGWarpMouseCursorPosition(gate.lastValid), "定位到虚拟主屏")
        _ = CGAssociateMouseAndMouseCursorPosition(1)
    }

    func checkedPosition() -> CGPoint? {
        guard let port, CGEvent.tapIsEnabled(tap: port),
              let boundary, let current = CGEvent(source: nil)?.location else { return nil }
        if !boundary.rect.contains(current) { return warp(boundary.lastValid) ? boundary.lastValid : nil }
        return current
    }

    private func warp(_ point: CGPoint) -> Bool {
        let result = CGWarpMouseCursorPosition(point)
        _ = CGAssociateMouseAndMouseCursorPosition(1)
        return result == .success
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByUserInput || type == .tapDisabledByTimeout {
            if type == .tapDisabledByTimeout, let port {
                CGEvent.tapEnable(tap: port, enable: true)
                if CGEvent.tapIsEnabled(tap: port) { return nil }
            }
            DispatchQueue.main.async { [weak self] in self?.failure("鼠标事件监视器失效。") }
            return nil
        }
        guard var gate = boundary else { return .passUnretained(event) }
        let kind: PointerBoundary.Kind
        switch type {
        case .mouseMoved: kind = .move
        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged: kind = .drag
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: kind = .down
        case .leftMouseUp, .rightMouseUp, .otherMouseUp: kind = .up
        case .scrollWheel: kind = .scroll
        default: return .passUnretained(event)
        }
        // CGEvent.location 已是 Quartz 全局逻辑点，不做 y 轴翻转，也不乘 Retina 比例。
        let previous = gate.lastValid
        let button = event.getIntegerValueField(.mouseEventButtonNumber)
        let action = gate.handle(kind, at: event.location, button: button)
        boundary = gate
        if (kind == .move || kind == .drag), previous != gate.lastValid {
            moved?()
            pointerUpdated?(gate.lastValid)
        }
        switch action {
        case .pass: return .passUnretained(event)
        case .suppress: return nil
        case .returnTo(let safe, let forward):
            if !warp(safe) {
                DispatchQueue.main.async { [weak self] in self?.failure("系统拒绝将光标送回虚拟主屏。") }
            }
            guard forward else { return nil }
            event.location = safe
            return .passUnretained(event)
        }
    }

    func remove() {
        boundary = nil
        moved = nil
        pointerUpdated = nil
        if let port { CGEvent.tapEnable(tap: port, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let port { CFMachPortInvalidate(port) }
        source = nil
        port = nil
    }
}
