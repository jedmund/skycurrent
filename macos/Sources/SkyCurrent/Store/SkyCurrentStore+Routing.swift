import AppKit
import Foundation

extension SkyCurrentStore {
    // MARK: - Bottom Pill Mode (Session-Only)

    var availableBottomPillModes: [BottomPillMode] {
        var modes = sortedActiveRoutes.map { BottomPillMode.browser($0.browser.id) }
        if pinnedIP != nil {
            modes.append(.hostsPin)
        }
        modes.append(.systemDNS)
        return modes
    }

    var resolvedBottomPillMode: BottomPillMode {
        let modes = availableBottomPillModes
        if bottomPillMode != .automatic && modes.contains(bottomPillMode) {
            return bottomPillMode
        }
        return modes.first ?? .systemDNS
    }

    func cycleBottomPillMode() {
        let modes = availableBottomPillModes
        guard modes.count > 1 else { return }
        let current = resolvedBottomPillMode
        if let idx = modes.firstIndex(of: current) {
            bottomPillMode = modes[(idx + 1) % modes.count]
        } else {
            bottomPillMode = modes[0]
        }
    }

    // MARK: - Background Route Health Monitor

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
        let watched = sortedActiveRoutes.map {
            RouteHealthEvaluator.WatchedRoute(name: $0.browser.name, ip: $0.ip)
        }
        routeAlert = RouteHealthEvaluator.evaluate(
            results: results,
            pinnedIP: pinnedIP,
            pinnedAgeLabel: pinnedAgeLabel,
            activeRoutes: watched
        )
    }

    private func runRouteHealthCheck() async {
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
            let fresh = await RouteHealthEvaluator.confirmedTest(against: existing) {
                await ProbeEngine.probeEdgeIP(candidate: cand, baselineMs: baseMs)
            }
            // A scan that started in the meantime reports its own warnings.
            if Task.isCancelled || isScanning { return }
            if fresh.error != nil {
                routeAlert = RouteHealthAlert(
                    ip: target.ip,
                    severity: .critical,
                    pillText: "Unreachable",
                    message: "\(target.label) (\(target.ip)) stopped responding — switch node",
                    isHostsPin: target.isHostsPin
                )
                return
            }
            if let prev = existing, RouteHealthEvaluator.isSlower(fresh, than: prev) {
                let delta = fresh.originTtfbMs - prev.originTtfbMs
                routeAlert = RouteHealthAlert(
                    ip: target.ip,
                    severity: .warning,
                    pillText: String(format: "+%.0f ms slower", delta),
                    message: String(
                        format: "%@ (%@) degraded to %.0f ms (+%.0f ms)",
                        target.label,
                        target.ip,
                        fresh.originTtfbMs,
                        delta
                    ),
                    isHostsPin: target.isHostsPin
                )
                return
            }
        }

        evaluateScannedRouteHealth()
    }

    // MARK: - Browser Launch & Override Reset

    func launchBrowserFromMenuBar(_ browser: BrowserApp, ip: String) {
        if SystemIntegration.isBrowserRunning(browser) {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = "Restart \(browser.name)?"
            alert.informativeText =
                "\(browser.name) is currently running. Chromium browsers only apply custom Akamai routing " +
                "when launched fresh.\n\nQuit and relaunch with your default profile routed to \(ip)?"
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
        alert.informativeText =
            "Quit and relaunch \(browser.name) with your default profile and normal DNS " +
            "(no SkyCurrent node override)?"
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
                try await SystemIntegration.launchBrowser(
                    browser,
                    ip: ip,
                    hideFlagBanner: self.hideUnsupportedFlagBanner
                )
                self.activeBrowserRoutes[browser.id] = ActiveBrowserRoute(
                    browser: browser,
                    ip: ip,
                    launchedAt: Date()
                )
                self.evaluateScannedRouteHealth()
                self.reconcileHealthMonitor()
                self.setStatus("Launched \(browser.name) routed to \(ip)", isPositive: true, autoResetSeconds: 4.5)
            } catch {
                self.setStatus(
                    "Could not launch \(browser.name): \(error.localizedDescription)",
                    isError: true,
                    autoResetSeconds: 5
                )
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
                try await SystemIntegration.launchBrowser(
                    browser,
                    ip: ip,
                    hideFlagBanner: self.hideUnsupportedFlagBanner
                )
                self.activeBrowserRoutes[browser.id] = ActiveBrowserRoute(
                    browser: browser,
                    ip: ip,
                    launchedAt: Date()
                )
                self.evaluateScannedRouteHealth()
                self.reconcileHealthMonitor()
                self.setStatus(
                    "Restarted \(browser.name) with default profile routed to \(ip)",
                    isPositive: true,
                    autoResetSeconds: 5
                )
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
}
