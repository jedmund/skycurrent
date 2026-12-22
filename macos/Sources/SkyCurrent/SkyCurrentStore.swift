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

    private var scanTask: Task<Void, Never>?
    private var liveTask: Task<Void, Never>?
    private var healthTask: Task<Void, Never>?
    private var autoRefreshTask: Task<Void, Never>?
    private var statusResetTask: Task<Void, Never>?
    private var workspaceObserver: NSObjectProtocol?
    private var didKickOffInitialScan = false
    private var locationCache: [String: String] = [:]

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

    func reconcileAutoRefreshTimer() {
        autoRefreshTask?.cancel()
        autoRefreshTask = nil
        let seconds = autoRefreshInterval.rawValue
        guard seconds > 0 else { return }

        autoRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(seconds))
                if Task.isCancelled { break }
                guard let self else { break }
                if !self.isScanning && !self.isLiveActive {
                    self.startScan()
                }
            }
        }
    }

    var visibleResults: [ProbeResult] {
        var effectiveOrder = sortOrder
        effectiveOrder.append(KeyPathComparator(\ProbeResult.sortOriginKey, order: .forward))

        let sorted: [ProbeResult]
        if sortFavoritesFirst {
            let favs = results.filter(\.isFavorite).sorted(using: effectiveOrder)
            let rest = results.filter { !$0.isFavorite }.sorted(using: effectiveOrder)
            sorted = favs + rest
        } else {
            sorted = results.sorted(using: effectiveOrder)
        }

        if filterMode == .all {
            return sorted
        }
        var seen: Set<String> = []
        var filtered: [ProbeResult] = []
        for item in sorted {
            let prefix = item.subnetPrefix
            if !seen.contains(prefix) || item.ip == pinnedIP || item.isFavorite || !activeBrowsers(for: item.ip).isEmpty {
                seen.insert(prefix)
                filtered.append(item)
            }
        }
        return filtered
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

    func launchBrowserFromMenuBar(_ browser: BrowserApp, ip: String) {
        if SystemIntegration.isBrowserRunning(browser) {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = "Restart \(browser.name)?"
            alert.informativeText = "\(browser.name) is currently running. Chromium browsers only apply custom Akamai routing when launched fresh.\n\nQuit and relaunch with your default profile routed to \(ip)?"
            alert.addButton(withTitle: "Restart \(browser.name)")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }

            pendingRestartBrowser = browser
            pendingRestartIP = ip
            confirmRestartAndLaunch()
            return
        }

        requestLaunchBrowser(browser, ip: ip)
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

    func removeCustomIP(_ ip: String) {
        customIPs.removeAll { $0 == ip }
        if let idx = results.firstIndex(where: { $0.ip == ip }) {
            let remainingSources = results[idx].sources.filter { $0 != "Custom" }
            if remainingSources.isEmpty && pinnedIP != ip && activeBrowsers(for: ip).isEmpty {
                results.remove(at: idx)
                if selectedIP == ip {
                    selectedIP = bestResult?.ip ?? results.first?.ip
                }
            }
        }
        setStatus("Removed custom IP \(ip)", autoResetSeconds: 3.5)
    }

    private func fetchLocationsInBackground(for ips: [String]) {
        let missing = ips.filter { locationCache[$0] == nil }
        guard !missing.isEmpty else {
            applyCachedLocations()
            return
        }
        Task { [weak self] in
            let found = await ProbeEngine.lookupLocations(ips: missing)
            guard let self, !found.isEmpty else { return }
            for (ip, loc) in found {
                self.locationCache[ip] = loc
            }
            self.applyCachedLocations()
        }
    }

    private func applyCachedLocations() {
        for idx in results.indices {
            if let loc = locationCache[results[idx].ip], !loc.isEmpty {
                results[idx].location = loc
            }
        }
    }

    // MARK: - Background Route Health Monitor (Degradation & Stale Pin Detection)

    func reconcileHealthMonitor() {
        let hasWatchedRoute = !activeBrowserRoutes.isEmpty || pinnedIP != nil
        if !hasWatchedRoute {
            healthTask?.cancel()
            healthTask = nil
            routeAlert = nil
            return
        }
        guard healthTask == nil else { return }

        healthTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(180))
                if Task.isCancelled { break }
                guard let self else { break }
                if !self.isScanning && !self.isLiveActive {
                    await self.runRouteHealthCheck()
                }
            }
        }
    }

    func evaluateScannedRouteHealth() {
        if let pinned = pinnedIP, let pinnedRes = results.first(where: { $0.ip == pinned }) {
            if pinnedRes.error != nil {
                routeAlert = RouteHealthAlert(
                    ip: pinned,
                    severity: .critical,
                    message: "Pinned hosts IP \(pinned) is unreachable — unpin or switch PoP",
                    isHostsPin: true
                )
                return
            }
            if let best = bestResult, best.ip != pinned, (pinnedRes.originTtfbMs - best.originTtfbMs) >= 45 {
                let ageNote = pinnedAgeLabel.map { " (\($0.lowercased()))" } ?? ""
                routeAlert = RouteHealthAlert(
                    ip: pinned,
                    severity: .warning,
                    message: String(format: "Pinned %@%@ is %.0f ms slower than %@", pinned, ageNote, pinnedRes.originTtfbMs - best.originTtfbMs, best.ip),
                    isHostsPin: true
                )
                return
            }
        }

        for route in sortedActiveRoutes {
            guard let res = results.first(where: { $0.ip == route.ip }) else { continue }
            if res.error != nil {
                routeAlert = RouteHealthAlert(
                    ip: route.ip,
                    severity: .critical,
                    message: "\(route.browser.name)'s PoP (\(route.ip)) stopped responding",
                    isHostsPin: false
                )
                return
            }
            if let best = bestResult, best.ip != route.ip, (res.originTtfbMs - best.originTtfbMs) >= 45 {
                routeAlert = RouteHealthAlert(
                    ip: route.ip,
                    severity: .warning,
                    message: String(format: "%@ (%@) is %.0f ms slower than %@", route.browser.name, route.ip, res.originTtfbMs - best.originTtfbMs, best.ip),
                    isHostsPin: false
                )
                return
            }
        }

        routeAlert = nil
    }

    private func runRouteHealthCheck() async {
        // Check pinned hosts IP first, then active browser routes
        var targets: [(ip: String, label: String, isHostsPin: Bool)] = []
        if let pinned = pinnedIP {
            targets.append((pinned, "Pinned hosts IP", true))
        }
        for route in sortedActiveRoutes where !targets.contains(where: { $0.ip == route.ip }) {
            targets.append((route.ip, route.browser.name, false))
        }
        guard !targets.isEmpty else {
            routeAlert = nil
            return
        }

        let baseMs = baseline?.ttfbMs ?? 0
        for target in targets {
            let existing = results.first(where: { $0.ip == target.ip })
            let cand = EdgeCandidate(
                ip: target.ip,
                sources: existing?.sources ?? (target.isHostsPin ? ["Hosts Pin"] : ["Active Browser"]),
                isCurrent: existing?.isCurrent ?? false,
                isPinned: target.isHostsPin
            )
            let fresh = await ProbeEngine.probeEdgeIP(candidate: cand, baselineMs: baseMs, warmCount: 2)
            if fresh.error != nil {
                routeAlert = RouteHealthAlert(
                    ip: target.ip,
                    severity: .critical,
                    message: "\(target.label) (\(target.ip)) stopped responding — switch PoP",
                    isHostsPin: target.isHostsPin
                )
                return
            }
            if let prev = existing, prev.error == nil, prev.originTtfbMs > 0, (fresh.originTtfbMs - prev.originTtfbMs) >= 35 {
                routeAlert = RouteHealthAlert(
                    ip: target.ip,
                    severity: .warning,
                    message: String(format: "%@ (%@) degraded to %.0f ms (+%.0f ms)", target.label, target.ip, fresh.originTtfbMs, fresh.originTtfbMs - prev.originTtfbMs),
                    isHostsPin: target.isHostsPin
                )
                return
            }
        }

        evaluateScannedRouteHealth()
    }

    // MARK: - Actions

    func startScan() {
        stopLiveMonitor()
        scanTask?.cancel()

        isScanning = true
        results = []
        selectedIP = nil
        userPickedIP = false
        scanCompleted = 0
        scanTotal = 0
        scanPhaseMessage = "Measuring AWS Tokyo baseline and discovering Akamai PoPs…"
        setStatus(scanPhaseMessage)

        let pinned = SystemIntegration.readPinnedIP()
        pinnedIP = pinned
        let detectedRoutes = SystemIntegration.detectActiveBrowserRoutes(browsers: browsers)
        for (id, route) in detectedRoutes {
            activeBrowserRoutes[id] = route
        }
        let activeIPs = Array(Set(activeBrowserRoutes.values.map(\.ip)))
        let customSnapshot = customIPs
        let favoriteSnapshot = favoriteIPs

        scanTask = Task {
            async let baselineTask = ProbeEngine.probeAWSBaseline()
            async let discoveryTask = ProbeEngine.discoverCandidates(
                pinnedIP: pinned,
                customIPs: customSnapshot,
                activeBrowserIPs: activeIPs,
                favoriteIPs: favoriteSnapshot
            )

            let (baseRes, (candidates, _)) = await (baselineTask, discoveryTask)
            if Task.isCancelled { return }

            self.baseline = baseRes
            self.scanTotal = candidates.count
            self.scanPhaseMessage = "Benchmarking \(candidates.count) Akamai edge IPs…"
            self.setStatus(self.scanPhaseMessage)
            self.fetchLocationsInBackground(for: candidates.map(\.ip))

            let baseMs = baseRes.ttfbMs
            let maxConcurrent = 2

            await withTaskGroup(of: ProbeResult.self) { group in
                var nextIdx = 0
                for _ in 0..<min(maxConcurrent, candidates.count) {
                    let cand = candidates[nextIdx]
                    nextIdx += 1
                    group.addTask {
                        await ProbeEngine.probeEdgeIP(candidate: cand, baselineMs: baseMs, warmCount: 3)
                    }
                }

                for await res in group {
                    if Task.isCancelled { break }
                    self.upsertResult(res)
                    self.scanCompleted += 1
                    self.scanPhaseMessage = "Tested \(self.scanCompleted) of \(self.scanTotal) PoPs…"
                    self.setStatus(self.scanPhaseMessage)

                    if !self.userPickedIP {
                        self.selectedIP = self.bestResult?.ip ?? self.results.first?.ip
                    }

                    if nextIdx < candidates.count {
                        let cand = candidates[nextIdx]
                        nextIdx += 1
                        group.addTask {
                            await ProbeEngine.probeEdgeIP(candidate: cand, baselineMs: baseMs, warmCount: 3)
                        }
                    }
                }
            }

            if Task.isCancelled { return }
            self.isScanning = false
            self.scannedAtText = Date().formatted(date: .omitted, time: .standard)
            if !self.userPickedIP {
                self.selectedIP = self.bestResult?.ip ?? self.results.first?.ip
            }
            self.evaluateScannedRouteHealth()
            self.reconcileHealthMonitor()
            self.reconcileAutoRefreshTimer()
            self.setStatus("Scanned \(self.results.count) Akamai PoPs at \(self.scannedAtText)")
        }
    }

    func retestSelected() {
        guard let target = selectedResult, retestingIP == nil, !isScanning else { return }
        retestingIP = target.ip
        setStatus("Running 5 warm probes on \(target.ip)…")

        let baseMs = baseline?.ttfbMs ?? 0
        let cand = EdgeCandidate(
            ip: target.ip,
            sources: target.sources,
            isCurrent: target.isCurrent,
            isPinned: target.ip == pinnedIP
        )

        Task {
            let updated = await ProbeEngine.probeEdgeIP(candidate: cand, baselineMs: baseMs, warmCount: 5)
            self.upsertResult(updated)
            self.retestingIP = nil
            if let err = updated.error {
                self.setStatus("Retest failed for \(updated.ip): \(err)", isError: true, autoResetSeconds: 4.5)
            } else {
                self.setStatus(
                    String(format: "Retested %@: %.1f ms median (±%.1f ms)", updated.ip, updated.originTtfbMs, updated.jitterMs),
                    isPositive: true,
                    autoResetSeconds: 4.5
                )
            }
        }
    }

    func probeCustomIP() {
        let trimmed = customIPInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ProbeEngine.isValidIPv4(trimmed) else {
            customIPError = "Enter a valid IPv4 address (e.g. 23.214.22.228)"
            return
        }

        customIPError = nil
        isProbingCustomIP = true
        if !customIPs.contains(trimmed) {
            customIPs.append(trimmed)
        }

        let baseMs = baseline?.ttfbMs ?? 0
        let cand = EdgeCandidate(
            ip: trimmed,
            sources: ["Custom"],
            isCurrent: false,
            isPinned: trimmed == pinnedIP
        )

        Task {
            self.fetchLocationsInBackground(for: [trimmed])
            let res = await ProbeEngine.probeEdgeIP(candidate: cand, baselineMs: baseMs, warmCount: 5)
            self.upsertResult(res)
            self.userPickedIP = true
            self.selectedIP = res.ip
            self.isProbingCustomIP = false
            self.customIPInput = ""
            self.showCustomIPSheet = false
            if let err = res.error {
                self.setStatus("\(res.ip): \(err)", isError: true, autoResetSeconds: 4.5)
            } else {
                self.setStatus(
                    String(format: "Added %@ (%.1f ms)", res.ip, res.originTtfbMs),
                    isPositive: true,
                    autoResetSeconds: 4.5
                )
            }
        }
    }

    // MARK: - Live Monitor

    func toggleLiveMonitor() {
        guard let ip = selectedIP else { return }
        if isLiveActive && liveIP == ip {
            stopLiveMonitor()
        } else {
            startLiveMonitor(for: ip)
        }
    }

    func startLiveMonitor(for ip: String) {
        liveTask?.cancel()
        isLiveActive = true
        liveIP = ip
        liveSamples = []

        liveTask = Task {
            for await sample in ProbeEngine.liveMonitorStream(ip: ip) {
                if Task.isCancelled { break }
                self.liveSamples.append(sample)
                if self.liveSamples.count > 24 {
                    self.liveSamples.removeFirst(self.liveSamples.count - 24)
                }
            }
        }
    }

    func stopLiveMonitor() {
        liveTask?.cancel()
        liveTask = nil
        isLiveActive = false
        liveIP = nil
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

    // MARK: - Browser Launch (Default Profile + Graceful Restart Prompt + Active Tracking)

    func requestLaunchDefaultBrowser() {
        guard let browser = defaultBrowser, let ip = selectedIP else { return }
        requestLaunchBrowser(browser, ip: ip)
    }

    func requestClearBrowserOverride(_ browser: BrowserApp) {
        if !SystemIntegration.isBrowserRunning(browser) {
            activeBrowserRoutes.removeValue(forKey: browser.id)
            evaluateScannedRouteHealth()
            reconcileHealthMonitor()
            setStatus("Cleared \(browser.name) override", autoResetSeconds: 3.5)
            return
        }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "Reset \(browser.name) routing?"
        alert.informativeText = "Quit and relaunch \(browser.name) with your default profile and normal DNS (no SkyCurrent PoP override)?"
        alert.addButton(withTitle: "Relaunch \(browser.name)")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        setStatus("Relaunching \(browser.name) with normal DNS…")
        Task {
            do {
                try await SystemIntegration.quitBrowserGracefully(browser)
                try await SystemIntegration.launchBrowserClean(browser)
                self.activeBrowserRoutes.removeValue(forKey: browser.id)
                self.evaluateScannedRouteHealth()
                self.reconcileHealthMonitor()
                self.setStatus("Relaunched \(browser.name) with normal DNS", isPositive: true, autoResetSeconds: 4.5)
            } catch {
                self.setStatus(error.localizedDescription, isError: true, autoResetSeconds: 5)
            }
        }
    }

    func requestLaunchBrowser(_ browser: BrowserApp, ip: String, fromMenuBar: Bool = false) {
        if SystemIntegration.isBrowserRunning(browser) {
            pendingRestartBrowser = browser
            pendingRestartIP = ip
            if fromMenuBar {
                showMenuBarRestartPrompt = true
            } else {
                showRestartAlert = true
            }
            return
        }

        Task {
            do {
                try await SystemIntegration.launchBrowser(browser, ip: ip, hideFlagBanner: self.hideUnsupportedFlagBanner)
                self.activeBrowserRoutes[browser.id] = ActiveBrowserRoute(
                    browser: browser,
                    ip: ip,
                    launchedAt: Date()
                )
                self.evaluateScannedRouteHealth()
                self.reconcileHealthMonitor()
                self.setStatus("Launched \(browser.name) routed to \(ip)", isPositive: true, autoResetSeconds: 4.5)
            } catch {
                self.setStatus("Could not launch \(browser.name): \(error.localizedDescription)", isError: true, autoResetSeconds: 5)
            }
        }
    }

    func confirmRestartAndLaunch() {
        guard let browser = pendingRestartBrowser, let ip = pendingRestartIP else { return }
        pendingRestartBrowser = nil
        pendingRestartIP = nil

        setStatus("Restarting \(browser.name) routed to \(ip)…")
        Task {
            do {
                try await SystemIntegration.quitBrowserGracefully(browser)
                try await SystemIntegration.launchBrowser(browser, ip: ip, hideFlagBanner: self.hideUnsupportedFlagBanner)
                self.activeBrowserRoutes[browser.id] = ActiveBrowserRoute(
                    browser: browser,
                    ip: ip,
                    launchedAt: Date()
                )
                self.evaluateScannedRouteHealth()
                self.reconcileHealthMonitor()
                self.setStatus("Restarted \(browser.name) with default profile routed to \(ip)", isPositive: true, autoResetSeconds: 5)
            } catch {
                self.setStatus(error.localizedDescription, isError: true, autoResetSeconds: 5)
            }
        }
    }

    func copyLaunchFlag() {
        guard let ip = selectedIP else { return }
        let flag = SystemIntegration.launchFlag(for: ip)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(flag, forType: .string)
        setStatus("Copied launch flag for \(ip)", isPositive: true, autoResetSeconds: 3.5)
    }

    // MARK: - Hosts File Pinning

    func togglePinSelected() {
        guard let ip = selectedIP, !isPinBusy else { return }
        if pinnedIP == ip {
            unpinHosts()
        } else {
            pinHosts(ip: ip)
        }
    }

    func pinHosts(ip: String) {
        isPinBusy = true
        setStatus("Requesting administrator permission to pin \(ip)…")
        Task {
            do {
                let updatedPin = try await SystemIntegration.setPinnedIP(ip)
                self.pinnedIP = updatedPin
                if updatedPin != nil {
                    let now = Date()
                    self.pinnedAt = now
                    UserDefaults.standard.set(now.timeIntervalSince1970, forKey: "pinnedAtTimestamp")
                }
                self.syncPinnedFlags()
                self.evaluateScannedRouteHealth()
                self.reconcileHealthMonitor()
                self.setStatus("Pinned \(ip) to /etc/hosts and flushed DNS", isPositive: true, autoResetSeconds: 5.5)
            } catch {
                self.setStatus(error.localizedDescription, isError: true, autoResetSeconds: 4.5)
            }
            self.isPinBusy = false
        }
    }

    func unpinHosts() {
        isPinBusy = true
        setStatus("Removing SkyCurrent /etc/hosts pin…")
        Task {
            do {
                let updatedPin = try await SystemIntegration.setPinnedIP(nil)
                self.pinnedIP = updatedPin
                if updatedPin == nil {
                    self.pinnedAt = nil
                    UserDefaults.standard.removeObject(forKey: "pinnedAtTimestamp")
                }
                self.syncPinnedFlags()
                self.evaluateScannedRouteHealth()
                self.reconcileHealthMonitor()
                self.setStatus("Removed /etc/hosts pin and flushed DNS", isPositive: true, autoResetSeconds: 4.5)
            } catch {
                self.setStatus(error.localizedDescription, isError: true, autoResetSeconds: 4.5)
            }
            self.isPinBusy = false
        }
    }

    // MARK: - Helpers

    private func upsertResult(_ res: ProbeResult) {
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

    private func syncPinnedFlags() {
        for idx in results.indices {
            results[idx].isPinned = (results[idx].ip == pinnedIP)
        }
    }

    private func syncFavoriteFlags() {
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
