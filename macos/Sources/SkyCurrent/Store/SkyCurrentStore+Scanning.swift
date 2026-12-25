import Foundation

extension SkyCurrentStore {
    // MARK: - Auto-Refresh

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

    // MARK: - Selection & Results

    func selectNode(_ ip: String) {
        userPickedIP = true
        selectedIP = ip
    }

    func upsertResult(_ res: ProbeResult, fromScan: Bool = false) {
        var copy = res
        copy.isPinned = (copy.ip == pinnedIP)
        copy.isFavorite = isFavorite(copy.ip)
        if let loc = locationCache[copy.ip], !loc.isEmpty {
            copy.location = loc
        }
        testedIPs.insert(copy.ip)
        if fromScan {
            results.replace(copy)
        } else {
            results.merge(copy)
        }
    }

    // MARK: - Discovery & Probing

    func startScan() {
        stopLiveMonitor()
        scanTask?.cancel()

        isScanning = true
        testedIPs = []
        scanCompleted = 0
        scanTotal = 0
        scanPhaseMessage = "Measuring AWS Tokyo baseline and discovering Akamai nodes…"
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
        let picked = userPickedIP ? selectedResult : nil

        scanTask = Task {
            await performScan(
                pinnedIP: pinned,
                customIPs: customSnapshot,
                activeBrowserIPs: activeIPs,
                favoriteIPs: favoriteSnapshot,
                picked: picked
            )
        }
    }

    private func performScan(
        pinnedIP: String?,
        customIPs: [String],
        activeBrowserIPs: [String],
        favoriteIPs: [String],
        picked: ProbeResult?
    ) async {
        async let baselineTask = ProbeEngine.probeAWSBaseline()
        async let discoveryTask = ProbeEngine.discoverCandidates(
            pinnedIP: pinnedIP,
            customIPs: customIPs,
            activeBrowserIPs: activeBrowserIPs,
            favoriteIPs: favoriteIPs
        )

        var (baseRes, (candidates, _)) = await (baselineTask, discoveryTask)
        if Task.isCancelled { return }

        guard !candidates.isEmpty else {
            isScanning = false
            reconcileHealthMonitor()
            reconcileAutoRefreshTimer()
            setStatus("Scan failed: no nodes found", isError: true, autoResetSeconds: 4.5)
            return
        }
        // DNS returns different nodes each time, so keep testing the one the user is looking at.
        if let picked, !candidates.contains(where: { $0.ip == picked.ip }) {
            candidates.append(EdgeCandidate(
                ip: picked.ip,
                sources: picked.sources,
                isCurrent: false,
                isPinned: picked.ip == pinnedIP
            ))
        }

        baseline = baseRes
        scanTotal = candidates.count
        scanPhaseMessage = "Benchmarking \(candidates.count) Akamai edge IPs…"
        setStatus(scanPhaseMessage)
        fetchLocationsInBackground(for: candidates.map(\.ip))

        await benchmarkCandidates(candidates, baselineMs: baseRes.ttfbMs)
        if Task.isCancelled { return }

        results.removeAll { !testedIPs.contains($0.ip) }
        isScanning = false
        scannedAtText = Date().formatted(date: .omitted, time: .standard)
        if !userPickedIP || selectedResult == nil {
            userPickedIP = false
            selectedIP = bestResult?.ip ?? results.first?.ip
        }
        evaluateScannedRouteHealth()
        reconcileHealthMonitor()
        reconcileAutoRefreshTimer()
        setStatus("Scanned \(results.count) Akamai nodes at \(scannedAtText)")
    }

    private func benchmarkCandidates(_ candidates: [EdgeCandidate], baselineMs: Double) async {
        let maxConcurrent = 2
        await withTaskGroup(of: ProbeResult.self) { group in
            var nextIdx = 0
            for _ in 0..<min(maxConcurrent, candidates.count) {
                let cand = candidates[nextIdx]
                nextIdx += 1
                group.addTask {
                    await ProbeEngine.probeEdgeIP(candidate: cand, baselineMs: baselineMs)
                }
            }

            for await res in group {
                if Task.isCancelled { break }
                upsertResult(res, fromScan: true)
                scanCompleted += 1
                scanPhaseMessage = "Tested \(scanCompleted) of \(scanTotal) nodes…"
                setStatus(scanPhaseMessage)

                if !userPickedIP {
                    selectedIP = bestResult?.ip ?? results.first?.ip
                }

                if nextIdx < candidates.count {
                    let cand = candidates[nextIdx]
                    nextIdx += 1
                    group.addTask {
                        await ProbeEngine.probeEdgeIP(candidate: cand, baselineMs: baselineMs)
                    }
                }
            }
        }
    }

    /// Tests one node and measures Tokyo again, so "vs Tokyo" compares times taken together.
    private func testNode(_ candidate: EdgeCandidate) async -> ProbeResult {
        async let tokyo = ProbeEngine.probeAWSBaseline()
        async let node = ProbeEngine.probeEdgeIP(candidate: candidate, baselineMs: baseline?.ttfbMs ?? 0)
        let (freshBaseline, result) = await (tokyo, node)

        if !isScanning, freshBaseline.error == nil, freshBaseline.ttfbMs > 0 {
            baseline = freshBaseline
        }
        upsertResult(result)
        return result
    }

    func retestSelected() {
        guard let target = selectedResult, retestingIP == nil, !isScanning else { return }
        retestingIP = target.ip
        setStatus("Re-testing \(target.ip)…")

        let cand = EdgeCandidate(
            ip: target.ip,
            sources: target.sources,
            isCurrent: target.isCurrent,
            isPinned: target.ip == pinnedIP
        )

        Task {
            let updated = await self.testNode(cand)
            self.retestingIP = nil
            if let err = updated.error {
                self.setStatus("Re-test failed for \(updated.ip): \(err)", isError: true, autoResetSeconds: 4.5)
            } else {
                let msg = String(
                    format: "Re-tested %@: %.1f ms median (±%.1f ms)",
                    updated.ip,
                    updated.originTtfbMs,
                    updated.jitterMs
                )
                self.setStatus(msg, isPositive: true, autoResetSeconds: 4.5)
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

        let cand = EdgeCandidate(
            ip: trimmed,
            sources: ["Custom"],
            isCurrent: false,
            isPinned: trimmed == pinnedIP
        )

        Task {
            self.fetchLocationsInBackground(for: [trimmed])
            let res = await self.testNode(cand)
            self.selectNode(res.ip)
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

    func removeCustomIP(_ ip: String) {
        customIPs.removeAll { $0 == ip }
        if let idx = results.firstIndex(where: { $0.ip == ip }) {
            let remainingSources = results[idx].sources.filter { $0 != "Custom" }
            if remainingSources.isEmpty && pinnedIP != ip && activeBrowsers(for: ip).isEmpty && !isFavorite(ip) {
                results.remove(at: idx)
                if selectedIP == ip {
                    selectedIP = bestResult?.ip ?? results.first?.ip
                }
            }
        }
        setStatus("Removed custom IP \(ip)", autoResetSeconds: 3.5)
    }

    // MARK: - Geolocation Cache

    func fetchLocationsInBackground(for ips: [String]) {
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

    func applyCachedLocations() {
        for idx in results.indices {
            if let loc = locationCache[results[idx].ip], !loc.isEmpty {
                results[idx].location = loc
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
}
