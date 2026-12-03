import Darwin
import Foundation

struct PausedProcessRecord: Codable, Equatable {
    let rootPID: pid_t
    let processIDs: [pid_t]
    let name: String
    let bundleIdentifier: String?
}

enum ProcessSignalError: LocalizedError {
    case processNotRunning
    case permissionDenied
    case signalFailed(Int32)

    var errorDescription: String? {
        switch self {
        case .processNotRunning:
            return "the app is no longer running"
        case .permissionDenied:
            return "macOS denied permission"
        case .signalFailed(let code):
            return String(cString: strerror(code))
        }
    }
}

struct ProcessTreeController {
    func pause(rootPID: pid_t, name: String, bundleIdentifier: String?) throws -> PausedProcessRecord {
        guard isRunning(rootPID) else { throw ProcessSignalError.processNotRunning }

        let processIDs = descendants(of: rootPID) + [rootPID]
        var stopped: [pid_t] = []

        for pid in processIDs {
            if kill(pid, SIGSTOP) == 0 {
                stopped.append(pid)
            } else if pid == rootPID {
                let errorCode = errno
                stopped.forEach { kill($0, SIGCONT) }
                throw signalError(errorCode)
            }
        }

        return PausedProcessRecord(
            rootPID: rootPID,
            processIDs: stopped,
            name: name,
            bundleIdentifier: bundleIdentifier
        )
    }

    func resume(_ record: PausedProcessRecord) throws {
        // Resume the app entry process first, then its helper processes.
        let orderedPIDs = [record.rootPID] + record.processIDs.filter { $0 != record.rootPID }.reversed()
        var rootResult: Int32 = -1
        var rootError: Int32 = 0

        for pid in orderedPIDs {
            let result = kill(pid, SIGCONT)
            if pid == record.rootPID {
                rootResult = result
                rootError = errno
            }
        }

        if rootResult != 0 && rootError != ESRCH {
            throw signalError(rootError)
        }
    }

    func descendants(of rootPID: pid_t) -> [pid_t] {
        var result: [pid_t] = []
        var pending = [rootPID]

        while let parent = pending.popLast() {
            let children = childPIDs(of: parent)
            pending.append(contentsOf: children)
            // Prepending ensures the deepest helpers are stopped first.
            result.insert(contentsOf: children, at: 0)
        }

        var seen = Set<pid_t>()
        return result.filter { pid in
            pid > 0 && pid != rootPID && seen.insert(pid).inserted
        }
    }

    func isRunning(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    private func childPIDs(of parentPID: pid_t) -> [pid_t] {
        let requiredCount = proc_listchildpids(parentPID, nil, 0)
        guard requiredCount > 0 else { return [] }

        // Unlike proc_listpids, this convenience wrapper returns a PID count.
        // Leave a little spare room in case a helper launches between calls.
        let capacity = Int(requiredCount) + 8
        var buffer = [pid_t](repeating: 0, count: capacity)
        let actualCount = buffer.withUnsafeMutableBytes { rawBuffer in
            proc_listchildpids(parentPID, rawBuffer.baseAddress, Int32(rawBuffer.count))
        }
        guard actualCount > 0 else { return [] }

        return Array(buffer.prefix(Int(actualCount))).filter { $0 > 0 }
    }

    private func signalError(_ errorCode: Int32) -> ProcessSignalError {
        switch errorCode {
        case ESRCH: return .processNotRunning
        case EPERM: return .permissionDenied
        default: return .signalFailed(errorCode)
        }
    }
}

enum PauseRecordStore {
    private static let key = "pausedProcessRecords"

    static func load(defaults: UserDefaults = .standard) -> [pid_t: PausedProcessRecord] {
        guard
            let data = defaults.data(forKey: key),
            let records = try? JSONDecoder().decode([PausedProcessRecord].self, from: data)
        else { return [:] }

        return Dictionary(uniqueKeysWithValues: records.map { ($0.rootPID, $0) })
    }

    static func save(_ records: [pid_t: PausedProcessRecord], defaults: UserDefaults = .standard) {
        let values = records.values.sorted { $0.rootPID < $1.rootPID }
        guard let data = try? JSONEncoder().encode(values) else { return }
        defaults.set(data, forKey: key)
    }
}

