import AppKit

@MainActor
final class PausedWindowDimmer {
    private var owners = Set<pid_t>()
    private var overlays: [Int: NSPanel] = [:]
    private var timer: Timer?

    func track(_ pids: Set<pid_t>) {
        guard pids != owners else { return }
        owners = pids
        timer?.invalidate()
        timer = nil
        if pids.isEmpty {
            overlays.values.forEach { $0.orderOut(nil) }
            overlays.removeAll()
            return
        }
        update()
        let timer = Timer(timeInterval: 0.3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func update() {
        // Verify the signal state before dimming, including after an external resume.
        let stopped = owners.filter { pid in
            var info = proc_bsdshortinfo()
            let size = Int32(MemoryLayout.size(ofValue: info))
            return proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size &&
                info.pbsi_status == UInt32(SSTOP)
        }
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                 kCGNullWindowID) as? [[String: Any]] ?? []
        let screenTop = NSScreen.screens.first?.frame.maxY ?? 0
        var visible = Set<Int>()
        var previousID: Int?
        for window in windows {
            guard let id = window[kCGWindowNumber as String] as? Int else { continue }
            defer { previousID = id }
            guard let owner = window[kCGWindowOwnerPID as String] as? pid_t, stopped.contains(owner),
                  window[kCGWindowLayer as String] as? Int == 0,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds), !rect.isEmpty else { continue }
            visible.insert(id)
            let frame = CGRect(x: rect.minX, y: screenTop - rect.maxY, width: rect.width, height: rect.height)
            let panel = overlays[id] ?? makePanel(frame: frame)
            overlays[id] = panel
            if panel.frame != frame { panel.setFrame(frame, display: true) }
            if !panel.isVisible || previousID != panel.windowNumber {
                panel.order(.above, relativeTo: id)
            }
        }
        for id in Set(overlays.keys).subtracting(visible) {
            overlays.removeValue(forKey: id)?.orderOut(nil)
        }
    }

    private func makePanel(frame: CGRect) -> NSPanel {
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        panel.contentView?.wantsLayer = true
        panel.contentView?.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.5).cgColor
        panel.contentView?.layer?.cornerRadius = 10
        return panel
    }
}
