import AppKit
import CoreGraphics
import os
#if SWIFT_PACKAGE
import DeskCore
import DisplayBridge
#endif

/// 只对指定应用做兼容处理，不截获快捷键，不调用截图、识字或翻译服务。
final class OverlayMonitor: @unchecked Sendable {
    private let layout: ActiveLayout
    private let baseLevel: Int
    private let ceiling: Int
    private let canvasID: CGWindowID
    private let callback: @MainActor (OverlayPolicy) -> Void
    private let queue = DispatchQueue(label: "local.NotchDesk.overlays", qos: .userInitiated,
                                      autoreleaseFrequency: .workItem)
    private struct Snapshot {
        var active = true
        var owners = [pid_t: Companion]()
        var policy = OverlayPolicy.idle
        var selectionEnded: TimeInterval = -.infinity
        var generation: UInt64 = 0
    }
    private let snapshot = OSAllocatedUnfairLock(initialState: Snapshot())
    // 仅在 queue 上访问。只有可见窗口 ID 集合改变，才取完整几何信息。
    private var timer: DispatchSourceTimer?
    private var lastIDs: Data?
    private var nextRefresh: TimeInterval = 0

    init(layout: ActiveLayout, canvasID: CGWindowID, baseLevel: Int, ceiling: Int,
         callback: @escaping @MainActor (OverlayPolicy) -> Void) {
        self.layout = layout
        self.canvasID = canvasID
        self.baseLevel = baseLevel
        self.ceiling = ceiling
        self.callback = callback
    }

    @MainActor func refreshOwners() {
        var owners = [pid_t: Companion]()
        for running in NSWorkspace.shared.runningApplications {
            if let family = Companion(bundle: running.bundleIdentifier) {
                owners[running.processIdentifier] = family
            }
        }
        if snapshot.withLock({ $0.owners }) == owners { expedite() }
        else { replaceOwners(owners) }
    }

    func replaceOwners(_ owners: [pid_t: Companion]) {
        let valid = snapshot.withLock { s in
            guard s.active else { return false }
            s.owners = owners
            s.generation &+= 1
            return true
        }
        guard valid else { return }
        queue.async { [weak self] in
            guard let self else { return }
            let enabled = self.snapshot.withLock { $0.active && !$0.owners.isEmpty }
            if !enabled {
                self.timer?.cancel()
                self.timer = nil
                self.lastIDs = nil
                self.publish(.idle, generation: self.snapshot.withLock { $0.generation })
                return
            }
            if self.timer == nil {
                let timer = DispatchSource.makeTimerSource(queue: self.queue)
                timer.setEventHandler { [weak self] in self?.inspect(force: false) }
                self.timer = timer
                timer.resume()
            }
            let youdao = self.snapshot.withLock { $0.owners.values.contains(.youdao) }
            let interval = youdao ? 65 : 160
            self.timer?.schedule(deadline: .now() + .milliseconds(interval),
                                 repeating: .milliseconds(interval), leeway: .milliseconds(10))
            self.inspect(force: true)
        }
    }

    func expedite() {
        guard snapshot.withLock({ $0.active && !$0.owners.isEmpty }) else { return }
        queue.async { [weak self] in self?.inspect(force: true) }
    }

    func family(of pid: pid_t) -> Companion? { snapshot.withLock { $0.owners[pid] } }
    var policy: OverlayPolicy { snapshot.withLock { $0.policy } }

    func preferQuietRecovery(frontmost: String?, now: TimeInterval) -> Bool {
        // 流中断可能先于遮罩出现，也可能在框选刚结束时送达。此时不应激活设置窗口抢焦点。
        let companion = Companion(bundle: frontmost)
        return snapshot.withLock {
            $0.active && (companion != nil || !$0.policy.selecting.isEmpty || now - $0.selectionEnded < 1)
        }
    }

    private func inspect(force: Bool) {
        let (owners, ticket) = snapshot.withLock { ($0.owners, $0.generation) }
        guard !owners.isEmpty else { return }
        let now = uptime
        let ids = NDOnscreenWindowIDs()
        if !force, now < nextRefresh, ids != nil, ids == lastIDs { return }
        lastIDs = ids
        nextRefresh = now + (policy.selecting.isEmpty ? 1.2 : 0.32)
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String: Any]] else {
            // 无法重新确认候选遮罩时，不能让镜像永久停留在最高层。
            lastIDs = nil
            publish(.idle, generation: ticket)
            return
        }
        // WindowServer 按从前到后返回可见窗口。仅在有道的副本重新排到画布之前时补一次置前。
        var canvasIndex: Int?
        var selected = [CompanionWindow]()
        var positions = [CGWindowID: Int]()
        for (index, info) in windows.enumerated() {
            guard let number = info[kCGWindowNumber as String] as? CGWindowID else { continue }
            if number == canvasID {
                canvasIndex = index
                continue
            }
            guard let pid = info[kCGWindowOwnerPID as String] as? Int32,
                  let family = owners[pid], let level = info[kCGWindowLayer as String] as? Int,
                  level > 0, let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { continue }
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            positions[number] = index
            selected.append(CompanionWindow(family: family, frame: frame, level: level, alpha: alpha,
                                            ownerPID: pid, windowID: number))
        }
        let result = OverlayPolicy.evaluate(selected, desktop: layout.desktop, panel: layout.panel,
                                             normalLevel: baseLevel, ceiling: ceiling)
        let duplicateIndex = result.duplicateID.flatMap { positions[$0] }
        let obscured = (duplicateIndex ?? Int.max) < (canvasIndex ?? 0)
        publish(result, generation: ticket, reorder: obscured)
    }

    private func publish(_ result: OverlayPolicy, generation: UInt64, reorder: Bool = false) {
        let now = uptime
        let changed = snapshot.withLock { s -> Bool in
            guard s.active, s.generation == generation, s.policy != result || reorder else { return false }
            if !s.policy.selecting.isEmpty && result.selecting.isEmpty { s.selectionEnded = now }
            s.policy = result
            return true
        }
        if changed {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.snapshot.withLock({ $0.active && $0.policy == result }) else { return }
                self.callback(result)
            }
        }
    }

    func close() {
        snapshot.withLock { s in
            s.active = false
            s.owners.removeAll()
            s.policy = .idle
            s.generation &+= 1
        }
        queue.async { [self] in
            timer?.cancel()
            timer = nil
            lastIDs = nil
        }
    }
}
