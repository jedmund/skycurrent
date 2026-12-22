import AppKit
import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
final class SkyCurrentStore {
    var baseline: BaselineResult?
    var results: [ProbeResult] = []
    var selectedIP: String? {
        didSet {
            if selectedIP != oldValue {
                handleSelectionChange(to: selectedIP)
            }
        }
    }
    var userPickedIP = false
    var filterMode: FilterMode = .all
    var isInspectorPresented = false
    var isCenterToolbarVisible = true
    var isInspectorToolbarVisible = false
    var centerToolbarOpacity: Double = 1.0
    var inspectorToolbarOpacity: Double = 0.0
    var sortOrder: [KeyPathComparator<ProbeResult>] = [
        KeyPathComparator(\ProbeResult.sortOriginKey, order: .forward)
    ]
    var columnCustomization: TableColumnCustomization<ProbeResult> = TableColumnCustomization<ProbeResult>() {
        didSet {
            if let data = try? JSONEncoder().encode(columnCustomization) {
                UserDefaults.standard.set(data, forKey: "tableColumnCustomizationV2")
            }
        }
    }
    var favoriteIPs: [String] = [] {
        didSet {
            UserDefaults.standard.set(favoriteIPs, forKey: "favoriteIPs")
        }
    }
    var sortFavoritesFirst: Bool = false {
        didSet {
            UserDefaults.standard.set(sortFavoritesFirst, forKey: "sortFavoritesFirst")
        }
    }
    var autoRefreshInterval: AutoRefreshInterval = .off {
        didSet {
            guard autoRefreshInterval != oldValue else { return }
            UserDefaults.standard.set(autoRefreshInterval.rawValue, forKey: AutoRefreshInterval.userDefaultsKey)
            reconcileAutoRefreshTimer()
        }
    }

    var browsers: [BrowserApp] = []
    var defaultBrowserID: String = "" {
        didSet {
            UserDefaults.standard.set(defaultBrowserID, forKey: "defaultBrowserID")
        }
    }
    var hideUnsupportedFlagBanner: Bool = false {
        didSet {
            UserDefaults.standard.set(hideUnsupportedFlagBanner, forKey: "hideUnsupportedFlagBanner")
        }
    }
    var launchAtLogin: Bool = false
    var launchAtLoginRequiresApproval: Bool = false
    var launchAtLoginError: String?

    var displayMode: AppDisplayMode = .dockAndMenuBar {
        didSet {
            guard displayMode != oldValue else { return }
            UserDefaults.standard.set(displayMode.rawValue, forKey: AppDisplayMode.userDefaultsKey)
            applyActivationPolicy()
            onDisplayModeChanged?()
        }
    }
    var onDisplayModeChanged: (() -> Void)?
    var onMenuBarIconNeedsUpdate: (() -> Void)?
    var openMainWindowHandler: (() -> Void)?
    var openSettingsWindowHandler: (() -> Void)?
    var activeBrowserRoutes: [String: ActiveBrowserRoute] = [:]
    var pinnedIP: String?
    var pinnedAt: Date?
    var routeAlert: RouteHealthAlert? {
        didSet {
            if routeAlert != oldValue {
                onMenuBarIconNeedsUpdate?()
            }
        }
    }
    var customIPs: [String] = [] {
        didSet {
            UserDefaults.standard.set(customIPs, forKey: "customIPs")
        }
    }

    var isScanning = false
    var scanCompleted = 0
    var scanTotal = 0
    var scanPhaseMessage = ""
    var scannedAtText = ""

    var retestingIP: String?
    var isPinBusy = false

    var isLiveActive = false
    var liveIP: String?
    var liveSamples: [LiveSample] = []

    var statusText = "Ready"
    var statusIsError = false
    var statusIsPositive = false

    // Dialog / sheet state
    var showCustomIPSheet = false
    var customIPInput = ""
    var customIPError: String?
    var isProbingCustomIP = false

    var pendingRestartBrowser: BrowserApp?
    var pendingRestartIP: String?
    var showRestartAlert = false
    var showMenuBarRestartPrompt = false

    var scanTask: Task<Void, Never>?
    var liveTask: Task<Void, Never>?
    var healthTask: Task<Void, Never>?
    var autoRefreshTask: Task<Void, Never>?
    private var statusResetTask: Task<Void, Never>?
    private var workspaceObserver: NSObjectProtocol?
    private var didKickOffInitialScan = false
    var locationCache: [String: String] = [:]

    init() {
        displayMode = AppDisplayMode.loadSaved()
        hideUnsupportedFlagBanner = UserDefaults.standard.bool(forKey: "hideUnsupportedFlagBanner")
        customIPs = (UserDefaults.standard.stringArray(forKey: "customIPs") ?? []).filter { ProbeEngine.isValidIPv4($0) }
        favoriteIPs = (UserDefaults.standard.stringArray(forKey: "favoriteIPs") ?? []).filter { ProbeEngine.isValidIPv4($0) }
        sortFavoritesFirst = UserDefaults.standard.bool(forKey: "sortFavoritesFirst")
        autoRefreshInterval = AutoRefreshInterval.loadSaved()
        if let colData = UserDefaults.standard.data(forKey: "tableColumnCustomizationV2"),
           let decoded = try? JSONDecoder().decode(TableColumnCustomization<ProbeResult>.self, from: colData) {
            columnCustomization = decoded
        }
        refreshLaunchAtLoginState()

        let detected = SystemIntegration.detectBrowsers()
        browsers = detected

        let savedID = UserDefaults.standard.string(forKey: "defaultBrowserID") ?? ""
        if detected.contains(where: { $0.id == savedID }) {
            defaultBrowserID = savedID
        } else {
            defaultBrowserID = detected.first?.id ?? ""
        }

        pinnedIP = SystemIntegration.readPinnedIP()
        if pinnedIP != nil {
            let ts = UserDefaults.standard.double(forKey: "pinnedAtTimestamp")
            pinnedAt = ts > 0 ? Date(timeIntervalSince1970: ts) : nil
        } else {
            UserDefaults.standard.removeObject(forKey: "pinnedAtTimestamp")
            pinnedAt = nil
        }
        activeBrowserRoutes = SystemIntegration.detectActiveBrowserRoutes(browsers: detected)

        if displayMode == .menuBarOnly {
            Task { @MainActor [weak self] in
                self?.ensureInitialScanStarted()
            }
        }

        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let terminatedURL = app.bundleURL?.standardizedFileURL
            let terminatedBundleID = app.bundleIdentifier
            Task { @MainActor [weak self] in
                guard let self else { return }
                let matchingIDs = self.activeBrowserRoutes.values
                    .filter { route in
                        if let terminatedURL {
                            return route.browser.appURL.standardizedFileURL == terminatedURL
                        }
                        return terminatedBundleID != nil && route.browser.bundleID == terminatedBundleID
                    }
                    .filter { !SystemIntegration.isBrowserRunning($0.browser) }
                    .map(\.browser.id)
                for id in matchingIDs {
                    self.activeBrowserRoutes.removeValue(forKey: id)
                }
                self.reconcileHealthMonitor()
            }
        }

        reconcileHealthMonitor()
        reconcileAutoRefreshTimer()
    }

    // MARK: - Derived State

    var defaultBrowser: BrowserApp? {
        browsers.first(where: { $0.id == defaultBrowserID }) ?? browsers.first
    }

    var alternateBrowsers: [BrowserApp] {
        guard let def = defaultBrowser else { return browsers }
        return browsers.filter { $0.id != def.id }
    }

    func activeBrowsers(for ip: String) -> [BrowserApp] {
        activeBrowserRoutes.values
            .filter { $0.ip == ip }
            .sorted { $0.browser.name < $1.browser.name }
            .map(\.browser)
    }

    var sortedActiveRoutes: [ActiveBrowserRoute] {
        activeBrowserRoutes.values.sorted { $0.browser.name < $1.browser.name }
    }

    var bestResult: ProbeResult? {
        results
            .filter { $0.error == nil && $0.originTtfbMs > 0 }
            .min(by: { $0.originTtfbMs < $1.originTtfbMs })
    }

    var currentResult: ProbeResult? {
        let currents = results.filter { $0.isCurrent && $0.error == nil && $0.originTtfbMs > 0 }
        if let fastestCurrent = currents.min(by: { $0.originTtfbMs < $1.originTtfbMs }) {
            return fastestCurrent
        }
        return results.first(where: { $0.isCurrent })
    }

    var selectedResult: ProbeResult? {
        guard let selectedIP else { return nil }
        return results.first(where: { $0.ip == selectedIP })
    }

    func isFavorite(_ ip: String) -> Bool {
        favoriteIPs.contains(ip)
    }

    func toggleFavorite(_ ip: String) {
        if let idx = favoriteIPs.firstIndex(of: ip) {
            favoriteIPs.remove(at: idx)
            setStatus("Removed \(ip) from favorites", autoResetSeconds: 3)
        } else if ProbeEngine.isValidIPv4(ip) {
            favoriteIPs.append(ip)
            setStatus("Added \(ip) to favorites", isPositive: true, autoResetSeconds: 3)
        }
        syncFavoriteFlags()
    }

    func clearFavorites() {
        guard !favoriteIPs.isEmpty else { return }
        favoriteIPs.removeAll()
        syncFavoriteFlags()
        setStatus("Cleared all favorites", autoResetSeconds: 3.5)
    }

    func setAutoRefreshInterval(_ interval: AutoRefreshInterval) {
        autoRefreshInterval = interval
        if interval == .off {
            setStatus("Auto-refresh turned off", autoResetSeconds: 3)
        } else {
            setStatus("Auto-refresh set to \(interval.title.lowercased())", isPositive: true, autoResetSeconds: 3.5)
        }
    }

    var visibleResults: [ProbeResult] {
        RouteRanking.visibleResults(
            from: results,
            sortOrder: sortOrder,
            options: RouteRanking.Options(
                sortFavoritesFirst: sortFavoritesFirst,
                filterMode: filterMode,
                pinnedIP: pinnedIP,
                activeBrowserIPs: Set(activeBrowserRoutes.values.map(\.ip))
            )
        )
    }

    var subtitleText: String {
        if let baseline {
            if baseline.error != nil {
                return "AWS Tokyo error"
            }
            if baseline.ttfbMs > 0 {
                return String(format: "AWS Tokyo %.1f ms", baseline.ttfbMs)
            }
        }
        return SkyCurrentConfig.targetHost
    }

    var scanProgressFraction: Double {
        guard isScanning else { return 0 }
        guard scanTotal > 0 else { return 0.18 }
        return min(1.0, 0.18 + (Double(scanCompleted) / Double(scanTotal)) * 0.82)
    }

    func isOptimal(_ result: ProbeResult) -> Bool {
        guard result.error == nil, result.originTtfbMs > 0 else { return false }
        if let base = baseline?.ttfbMs, base > 0 {
            return (result.originTtfbMs - base) <= 30.0
        }
        return result.originTtfbMs <= 145.0
    }

    func isSlow(_ result: ProbeResult) -> Bool {
        guard result.error == nil, result.originTtfbMs > 0 else { return true }
        if let base = baseline?.ttfbMs, base > 0 {
            return (result.originTtfbMs - base) > 80.0
        }
        return result.originTtfbMs > 200.0
    }

    func applyActivationPolicy() {
        guard let app = NSApp else { return }
        if app.activationPolicy() != displayMode.activationPolicy {
            app.setActivationPolicy(displayMode.activationPolicy)
        }
        // Keep currently open Settings / main windows focused when switching policies
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func ensureInitialScanStarted() {
        guard !didKickOffInitialScan else { return }
        didKickOffInitialScan = true
        if results.isEmpty && !isScanning {
            startScan()
        }
    }

    func openMainWindow() {
        if let handler = openMainWindowHandler {
            handler()
        } else if let win = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" }) {
            win.makeKeyAndOrderFront(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            NSApp.windows.first(where: { $0.identifier?.rawValue == "main" })?.makeKeyAndOrderFront(nil)
        }
    }

    func openSettingsWindow() {
        if let handler = openSettingsWindowHandler {
            handler()
        } else if let appMenu = NSApp.mainMenu?.items.first?.submenu,
                  let settingsItem = appMenu.items.first(where: { $0.keyEquivalent == "," }),
                  let action = settingsItem.action {
            NSApp.sendAction(action, to: settingsItem.target, from: settingsItem)
        }
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func refreshLaunchAtLoginState() {
        let status = SystemIntegration.launchAtLoginStatus()
        launchAtLogin = (status == .enabled)
        launchAtLoginRequiresApproval = (status == .requiresApproval)
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginError = nil
        do {
            try SystemIntegration.setLaunchAtLogin(enabled)
            refreshLaunchAtLoginState()
        } catch {
            refreshLaunchAtLoginState()
            launchAtLoginError = error.localizedDescription
        }
    }

    var pinnedAgeLabel: String? {
        guard pinnedIP != nil, let pinnedAt else { return nil }
        let hours = Int(Date().timeIntervalSince(pinnedAt) / 3600)
        if hours < 1 { return "Pinned just now" }
        if hours < 24 { return "Pinned \(hours)h ago" }
        let days = hours / 24
        return "Pinned \(days)d ago"
    }

    private func handleSelectionChange(to newIP: String?) {
        guard let newIP else {
            stopLiveMonitor()
            return
        }
        if isLiveActive && liveIP != newIP {
            startLiveMonitor(for: newIP)
        }
    }

    // MARK: - Helpers

    func upsertResult(_ res: ProbeResult) {
        var copy = res
        copy.isPinned = (copy.ip == pinnedIP)
        copy.isFavorite = isFavorite(copy.ip)
        if let loc = locationCache[copy.ip], !loc.isEmpty {
            copy.location = loc
        }
        if let idx = results.firstIndex(where: { $0.ip == copy.ip }) {
            results[idx] = copy
        } else {
            results.append(copy)
        }
    }

    func syncPinnedFlags() {
        for idx in results.indices {
            results[idx].isPinned = (results[idx].ip == pinnedIP)
        }
    }

    func syncFavoriteFlags() {
        for idx in results.indices {
            results[idx].isFavorite = isFavorite(results[idx].ip)
        }
    }

    func setStatus(_ message: String, isError: Bool = false, isPositive: Bool = false, autoResetSeconds: Double = 0) {
        statusText = message
        statusIsError = isError
        statusIsPositive = isPositive
        statusResetTask?.cancel()
        if autoResetSeconds > 0 {
            statusResetTask = Task {
                try? await Task.sleep(for: .seconds(autoResetSeconds))
                if Task.isCancelled { return }
                self.statusText = self.scannedAtText.isEmpty
                    ? "Ready"
                    : "Scanned \(self.results.count) Akamai PoPs at \(self.scannedAtText)"
                self.statusIsError = false
                self.statusIsPositive = false
            }
        }
    }
}
