import AppKit
import Combine
import Darwin

struct AppProcess: Identifiable {
    let application: NSRunningApplication
    let name: String
    let bundleIdentifier: String?
    let icon: NSImage
    let isPaused: Bool

    var id: pid_t { application.processIdentifier }
}

@MainActor
final class AppStore: ObservableObject {
    @Published private(set) var apps: [AppProcess] = []
    @Published private(set) var pausedCount = 0
    @Published var errorMessage: String?
    @Published private(set) var cpuUsage: [pid_t: Double] = [:]
    @Published private(set) var totalCPU: Double?

    func monitorCPU() async {
        cpuUsage = [:]
        totalCPU = nil
        var previous = CPUUsage.systemTicks()
        while !Task.isCancelled {
            let roots = Set(apps.map(\.id))
            let sample = await Task.detached(priority: .utility) {
                CPUUsage.read(roots: roots)
            }.value
            guard !Task.isCancelled else { return }
            cpuUsage = sample
            let current = CPUUsage.systemTicks()
            if let current, let previous {
                let delta = zip(current, previous).map { UInt64($0 &- $1) }
                let total = delta.reduce(0, +)
                if total > 0 {
                    totalCPU = 100 * Double(total - delta[Int(CPU_STATE_IDLE)]) / Double(total)
                }
            }
            previous = current
            try? await Task.sleep(for: .seconds(2))
        }
    }

    private let controller: ProcessTreeController
    private let dimmer = PausedWindowDimmer()
    private var pausedRecords: [pid_t: PausedProcessRecord]
    private var refreshTimer: Timer?
    private var workspaceObservers: [NSObjectProtocol] = []

    init(controller: ProcessTreeController = ProcessTreeController()) {
        self.controller = controller
        self.pausedRecords = PauseRecordStore.load()
        discardStaleRecords()
        refresh()
        startObserving()
    }

    deinit {
        refreshTimer?.invalidate()
        workspaceObservers.forEach(NotificationCenter.default.removeObserver)
    }

    func toggle(_ app: AppProcess) {
        errorMessage = nil

        if let record = pausedRecords[app.id] {
            do {
                try controller.resume(record)
                pausedRecords.removeValue(forKey: app.id)
            } catch {
                errorMessage = "Couldn’t resume \(app.name): \(error.localizedDescription)"
            }
        } else {
            do {
                let record = try controller.pause(
                    rootPID: app.id,
                    name: app.name,
                    bundleIdentifier: app.bundleIdentifier
                )
                pausedRecords[app.id] = record
            } catch {
                errorMessage = "Couldn’t pause \(app.name): \(error.localizedDescription)"
            }
        }

        PauseRecordStore.save(pausedRecords)
        refresh()
    }

    func resumeAll() {
        errorMessage = nil
        var failures: [String] = []

        for (pid, record) in pausedRecords {
            do {
                try controller.resume(record)
                pausedRecords.removeValue(forKey: pid)
            } catch {
                failures.append(record.name)
            }
        }

        PauseRecordStore.save(pausedRecords)
        if !failures.isEmpty {
            errorMessage = "Couldn’t resume: \(failures.sorted().joined(separator: ", "))"
        }
        refresh()
    }

    func refresh() {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let blockedBundleIDs: Set<String> = [
            "com.apple.finder",
            "com.apple.dock",
            "com.apple.SystemUIServer",
            Bundle.main.bundleIdentifier ?? "com.kartikkhorwal.apppauser"
        ]

        apps = NSWorkspace.shared.runningApplications
            .filter { app in
                app.processIdentifier != ownPID &&
                !app.isTerminated &&
                app.activationPolicy == .regular &&
                !blockedBundleIDs.contains(app.bundleIdentifier ?? "") &&
                app.localizedName != nil
            }
            .map { app in
                AppProcess(
                    application: app,
                    name: app.localizedName ?? "Unknown App",
                    bundleIdentifier: app.bundleIdentifier,
                    icon: app.icon ?? NSWorkspace.shared.icon(forFile: app.bundleURL?.path ?? ""),
                    isPaused: pausedRecords[app.processIdentifier] != nil
                )
            }
            .sorted {
                if $0.isPaused != $1.isPaused { return $0.isPaused }
                return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }

        pausedCount = pausedRecords.count
        dimmer.track(Set(pausedRecords.values.flatMap(\.processIDs)))
    }

    private func discardStaleRecords() {
        pausedRecords = pausedRecords.filter { pid, record in
            guard kill(pid, 0) == 0 || errno == EPERM else { return false }
            guard let expectedBundleID = record.bundleIdentifier else { return true }
            return NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == expectedBundleID
        }
        PauseRecordStore.save(pausedRecords)
    }

    private func startObserving() {
        let center = NSWorkspace.shared.notificationCenter
        let notifications: [Notification.Name] = [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification
        ]

        workspaceObservers = notifications.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        }

        refreshTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }
}

private enum CPUUsage {
    static func systemTicks() -> [UInt32]? {
        var ticks = [integer_t](repeating: 0, count: Int(CPU_STATE_MAX))
        var count = mach_msg_type_number_t(ticks.count)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        guard host_statistics(host, HOST_CPU_LOAD_INFO, &ticks, &count) == KERN_SUCCESS else { return nil }
        return ticks.map(UInt32.init(bitPattern:))
    }

    static func read(roots: Set<pid_t>) -> [pid_t: Double] {
        let ps = Process()
        let pipe = Pipe()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-axo", "pid=,ppid=,pcpu="]
        ps.environment = ["LC_ALL": "C"]
        ps.standardOutput = pipe
        do { try ps.run() } catch { return [:] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        ps.waitUntilExit()
        guard ps.terminationStatus == 0 else { return [:] }

        var children: [pid_t: [pid_t]] = [:]
        var usage: [pid_t: Double] = [:]
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let columns = line.split(whereSeparator: \.isWhitespace)
            guard columns.count == 3, let pid = pid_t(columns[0]),
                  let parent = pid_t(columns[1]), let cpu = Double(columns[2]) else { continue }
            children[parent, default: []].append(pid)
            usage[pid] = cpu
        }
        var totals: [pid_t: Double] = [:]
        for root in roots where usage[root] != nil {
            var pending = [root]
            var total = 0.0
            while let pid = pending.popLast() {
                total += usage[pid, default: 0]
                pending.append(contentsOf: children[pid, default: []].filter { !roots.contains($0) })
            }
            totals[root] = total
        }
        return totals
    }
}

