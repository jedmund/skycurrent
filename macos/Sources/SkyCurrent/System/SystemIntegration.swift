import AppKit
import Foundation
import ServiceManagement

enum SystemIntegration {
    // MARK: - Browser Discovery with Native AppKit Icons

    @MainActor
    static func detectBrowsers() -> [BrowserApp] {
        let specs: [(id: String, name: String, bundleIDs: [String], bundleNames: [String])] = [
            ("vivaldi", "Vivaldi", ["com.vivaldi.Vivaldi"], ["Vivaldi.app"]),
            ("chrome", "Google Chrome", ["com.google.Chrome"], ["Google Chrome.app"]),
            ("iron", "SRWare Iron", ["com.srware.iron", "de.srware.iron"], ["Iron.app", "SRWare Iron.app"]),
            ("edge", "Microsoft Edge", ["com.microsoft.edgemac"], ["Microsoft Edge.app"]),
            ("brave", "Brave", ["com.brave.Browser"], ["Brave Browser.app"]),
            ("chromium", "Chromium", ["org.chromium.Chromium"], ["Chromium.app"]),
        ]

        let roots: [URL] = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
        ]

        var found: [BrowserApp] = []
        var seen: Set<String> = []

        for spec in specs {
            var resolvedURL: URL?
            for bid in spec.bundleIDs {
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) {
                    resolvedURL = url
                    break
                }
            }
            if resolvedURL == nil {
                outer: for root in roots {
                    for bundleName in spec.bundleNames {
                        let candidate = root.appendingPathComponent(bundleName, isDirectory: true)
                        if FileManager.default.fileExists(atPath: candidate.path) {
                            resolvedURL = candidate
                            break outer
                        }
                    }
                }
            }

            if let appURL = resolvedURL, !seen.contains(spec.id) {
                seen.insert(spec.id)
                let actualBundleID = Bundle(url: appURL)?.bundleIdentifier ?? spec.bundleIDs.first ?? ""
                let icon = NSWorkspace.shared.icon(forFile: appURL.path)
                icon.size = NSSize(width: 32, height: 32)
                let menuIcon = (icon.copy() as? NSImage) ?? icon
                menuIcon.size = NSSize(width: 16, height: 16)
                found.append(BrowserApp(
                    id: spec.id,
                    name: spec.name,
                    bundleID: actualBundleID,
                    appURL: appURL,
                    icon: icon,
                    menuIcon: menuIcon
                ))
            }
        }
        return found
    }

    @MainActor
    private static func runningApplications(for browser: BrowserApp) -> [NSRunningApplication] {
        let targetURL = browser.appURL.standardizedFileURL
        return NSWorkspace.shared.runningApplications.filter { app in
            if let appURL = app.bundleURL?.standardizedFileURL {
                return appURL == targetURL
            }
            return !browser.bundleID.isEmpty && app.bundleIdentifier == browser.bundleID
        }
    }

    @MainActor
    static func isBrowserRunning(_ browser: BrowserApp) -> Bool {
        !runningApplications(for: browser).isEmpty
    }

    @MainActor
    static func quitBrowserGracefully(_ browser: BrowserApp) async throws {
        let apps = runningApplications(for: browser)
        for app in apps {
            app.terminate()
        }

        let deadline = ContinuousClock.now + .seconds(6)
        while ContinuousClock.now < deadline {
            if !isBrowserRunning(browser) {
                // Brief settle so Chromium releases its profile singleton lock cleanly
                try? await Task.sleep(for: .milliseconds(250))
                return
            }
            try? await Task.sleep(for: .milliseconds(150))
        }

        throw NSError(
            domain: "SkyCurrent",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "\(browser.name) did not exit in time. Please quit it and try again."]
        )
    }

    @MainActor
    static func launchBrowser(_ browser: BrowserApp, ip: String, hideFlagBanner: Bool = false) async throws {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        var args = [
            "--host-resolver-rules=MAP \(SkyCurrentConfig.targetHost) \(ip)",
        ]
        if hideFlagBanner {
            args.append("--test-type")
        }
        args.append("https://\(SkyCurrentConfig.targetHost)")
        config.arguments = args
        _ = try await NSWorkspace.shared.openApplication(at: browser.appURL, configuration: config)
    }

    @MainActor
    static func launchBrowserClean(_ browser: BrowserApp) async throws {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        config.arguments = []
        _ = try await NSWorkspace.shared.openApplication(at: browser.appURL, configuration: config)
    }

    // MARK: - Launch at Login (SMAppService)

    static func launchAtLoginStatus() -> SMAppService.Status {
        SMAppService.mainApp.status
    }

    static func isLaunchAtLoginEnabled() -> Bool {
        SMAppService.mainApp.status == .enabled
    }

    static func setLaunchAtLogin(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }

    static func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    static func launchFlag(for ip: String) -> String {
        "--host-resolver-rules=\"MAP \(SkyCurrentConfig.targetHost) \(ip.trimmingCharacters(in: .whitespacesAndNewlines))\""
    }

    /// Inspects currently running Chromium browser processes for `--host-resolver-rules=MAP game.granbluefantasy.jp <IP>`
    /// so SkyCurrent can detect active node routes even across app restarts.
    @MainActor
    static func detectActiveBrowserRoutes(browsers: [BrowserApp]) -> [String: ActiveBrowserRoute] {
        var active: [String: ActiveBrowserRoute] = [:]
        for browser in browsers {
            for app in runningApplications(for: browser) {
                if let ip = extractMappedIP(pid: app.processIdentifier) {
                    active[browser.id] = ActiveBrowserRoute(
                        browser: browser,
                        ip: ip,
                        launchedAt: app.launchDate ?? Date()
                    )
                    break
                }
            }
        }
        return active
    }

    private static func extractMappedIP(pid: pid_t) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/ps")
        proc.arguments = ["-ww", "-o", "args=", "-p", "\(pid)"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
        } catch {
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        guard let cmdline = String(data: data, encoding: .utf8) else { return nil }

        // Look for: MAP game.granbluefantasy.jp <IP>
        let needle = "MAP \(SkyCurrentConfig.targetHost) "
        guard let range = cmdline.range(of: needle) else { return nil }
        let after = cmdline[range.upperBound...]
        let token = after.prefix { ch in
            ch.isNumber || ch == "."
        }
        let ip = String(token)
        return ProbeEngine.isValidIPv4(ip) ? ip : nil
    }

    // MARK: - /etc/hosts Pinning

    static let hostsPath = "/etc/hosts"

    static func readPinnedIP() -> String? {
        guard let content = try? String(contentsOfFile: hostsPath, encoding: .utf8) else {
            return nil
        }
        let lines = content.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var inBlock = false
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line == SkyCurrentConfig.hostsMarkerStart {
                inBlock = true
                continue
            }
            if line == SkyCurrentConfig.hostsMarkerEnd {
                inBlock = false
                continue
            }
            if inBlock && !line.isEmpty && !line.hasPrefix("#") {
                let fields = line.split(whereSeparator: { $0.isWhitespace })
                if fields.count >= 2 && String(fields[1]) == SkyCurrentConfig.targetHost {
                    let ip = String(fields[0])
                    if ProbeEngine.isValidIPv4(ip) {
                        return ip
                    }
                }
            }
        }
        return nil
    }

    static func buildUpdatedHostsContent(existing: String, newIP: String?) -> String {
        let eol = existing.contains("\r\n") ? "\r\n" : "\n"
        let normalized = existing.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        var kept: [String] = []
        var inBlock = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == SkyCurrentConfig.hostsMarkerStart {
                inBlock = true
                continue
            }
            if trimmed == SkyCurrentConfig.hostsMarkerEnd {
                inBlock = false
                continue
            }
            if !inBlock {
                kept.append(line)
            }
        }

        while let last = kept.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            kept.removeLast()
        }

        if let newIP, !newIP.isEmpty {
            if !kept.isEmpty { kept.append("") }
            kept.append(SkyCurrentConfig.hostsMarkerStart)
            kept.append("\(newIP) \(SkyCurrentConfig.targetHost)")
            kept.append(SkyCurrentConfig.hostsMarkerEnd)
        }

        return kept.joined(separator: eol) + eol
    }

    static func setPinnedIP(_ ip: String?) async throws -> String? {
        if let ip, !ip.isEmpty, !ProbeEngine.isValidIPv4(ip) {
            throw ProbeError.invalidIP(ip)
        }
        let existing = try String(contentsOfFile: hostsPath, encoding: .utf8)
        let updated = buildUpdatedHostsContent(existing: existing, newIP: ip)

        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("skycurrent-hosts-\(UUID().uuidString).tmp")
        try updated.write(to: tmpURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tmpURL) }

        let escapedTmp = "'" + tmpURL.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let shellCmd = "cp \(escapedTmp) /etc/hosts && chmod 644 /etc/hosts && dscacheutil -flushcache && killall -HUP mDNSResponder"
        let appleScript = "do shell script \"\(shellCmd.replacingOccurrences(of: "\"", with: "\\\""))\" with administrator privileges"

        try await Task.detached {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            proc.arguments = ["-e", appleScript]
            let errPipe = Pipe()
            proc.standardError = errPipe
            try proc.run()
            proc.waitUntilExit()
            if proc.terminationStatus != 0 {
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                let msg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Failed to update /etc/hosts"
                if msg.lowercased().contains("user canceled") || msg.contains("-128") {
                    throw NSError(domain: "SkyCurrent", code: 128, userInfo: [NSLocalizedDescriptionKey: "Administrator prompt canceled"])
                }
                throw NSError(domain: "SkyCurrent", code: Int(proc.terminationStatus), userInfo: [NSLocalizedDescriptionKey: msg])
            }
        }.value

        return readPinnedIP()
    }
}
