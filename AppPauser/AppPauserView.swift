import AppKit
import ServiceManagement
import SwiftUI

private enum AppFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case paused = "Paused"

    var id: Self { self }
}

struct AppPauserView: View {
    @EnvironmentObject private var appStore: AppStore
    @State private var searchText = ""
    @FocusState private var searchFocused: Bool
    @State private var filter: AppFilter = .all
    @State private var loginStatus = SMAppService.mainApp.status
    @State private var changingLogin = false

    private var visibleApps: [AppProcess] {
        appStore.apps.filter { app in
            let matchesFilter = filter == .all || app.isPaused
            let matchesSearch = searchText.isEmpty ||
                app.name.localizedCaseInsensitiveContains(searchText)
            return matchesFilter && matchesSearch
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            appList
            footer
        }
        .frame(width: 360, height: 480)
        .task { await appStore.monitorCPU() }
        .task {
            await Task.yield()
            searchFocused = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            searchFocused = true
        }
        .onAppear { loginStatus = SMAppService.mainApp.status }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginStatus = SMAppService.mainApp.status
        }
    }

    private var header: some View {
        VStack(spacing: 8) {
            HStack {
                Text("Hold That App")
                    .font(.headline)

                Spacer()

                CPUPercentage(value: appStore.totalCPU, normalColor: .green)
                    .accessibilityLabel("Total CPU usage")
                    .help("CPU usage across all cores on this Mac")
            }

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)

                TextField("Search apps", text: $searchText)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)

                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))

            FilterTabs(selection: $filter)
                .frame(maxWidth: .infinity)
                .frame(height: 32)
        }
        .padding(12)
    }

    @ViewBuilder
    private var appList: some View {
        if let error = appStore.errorMessage {
            VStack(spacing: 8) {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)

                Button("Dismiss") { appStore.errorMessage = nil }
                    .buttonStyle(.link)
            }
            .padding(12)
        }

        if visibleApps.isEmpty {
            ContentUnavailableView(
                filter == .paused ? "No Paused Apps" : "No Apps Found",
                systemImage: filter == .paused ? "pause.circle" : "magnifyingglass",
                description: Text(filter == .paused ? "Apps you pause will appear here." : "Try a different search.")
            )
            .frame(maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(visibleApps) { app in
                        AppRow(app: app, cpu: appStore.cpuUsage[app.id]) {
                            appStore.toggle(app)
                        }
                    }
                }
            }
        }
    }

    private var footer: some View {
        HStack {
            Toggle("Start at login", isOn: Binding(
                get: { loginStatus == .enabled || loginStatus == .requiresApproval },
                set: setStartAtLogin
            ))
            .toggleStyle(.checkbox)
            .disabled(changingLogin)

            Spacer()

            Button("Quit") { NSApp.terminate(nil) }
                .controlSize(.small)
            Menu {
                Button("Resume All") { appStore.resumeAll() }
                    .disabled(appStore.pausedCount == 0)
                if loginStatus == .requiresApproval {
                    Button("Open Login Items Settings") { SMAppService.openSystemSettingsLoginItems() }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Options")
            .help("Options")
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
    }

    private func setStartAtLogin(_ enabled: Bool) {
        changingLogin = true
        Task { @MainActor in
            let service = SMAppService.mainApp
            defer {
                loginStatus = service.status
                changingLogin = false
            }
            do {
                if enabled {
                    try service.register()
                    if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
                } else {
                    try await service.unregister()
                }
            } catch {
                appStore.errorMessage = "Couldn’t update Start at login. \(error.localizedDescription)"
            }
        }
    }
}

private struct FilterTabs: View {
    @Binding var selection: AppFilter

    var body: some View {
        HStack(spacing: 2) {
            ForEach(AppFilter.allCases) { tab in
                Button {
                    selection = tab
                } label: {
                    Text(tab.rawValue)
                        .font(.callout.weight(selection == tab ? .semibold : .regular))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(selection == tab ? Color.white.opacity(0.18) : .clear,
                                    in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == tab ? .isSelected : [])
            }
        }
        .padding(2)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct CPUPercentage: View {
    let value: Double?
    let normalColor: Color

    private var color: Color {
        guard let value else { return .secondary }
        if value >= 80 { return .red }
        if value >= 50 { return .orange }
        return normalColor
    }

    var body: some View {
        Text(value.map { String(format: "%.1f%%", $0) } ?? "—")
            .font(.caption.monospacedDigit())
            .foregroundStyle(color)
            .accessibilityValue(value.map { String(format: "%.1f percent", $0) } ?? "Unavailable")
    }
}

private struct AppRow: View {
    let app: AppProcess
    let cpu: Double?
    let action: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: app.icon)
                .resizable()
                .scaledToFit()
                .frame(width: 32, height: 32)
                .opacity(app.isPaused ? 0.55 : 1)

            VStack(alignment: .leading, spacing: 2) {
                Text(app.name)
                    .lineLimit(1)

                CPUPercentage(value: cpu, normalColor: .secondary)
                    .accessibilityLabel("App CPU usage")
                    .help("Recent CPU usage including child processes. 100% is one CPU core.")
            }

            Spacer(minLength: 12)

            Button(action: action) {
                Image(systemName: app.isPaused ? "play.fill" : "pause.fill")
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
                .buttonStyle(.plain)
                .accessibilityLabel("\(app.isPaused ? "Resume" : "Pause") \(app.name)")
                .help("\(app.isPaused ? "Resume" : "Pause") \(app.name)")
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .contentShape(Rectangle())
    }
}

