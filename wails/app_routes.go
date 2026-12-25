package main

import (
	"context"
	"fmt"
	"net"
	"sort"
	"strings"
	"time"

	wailsRuntime "github.com/wailsapp/wails/v2/pkg/runtime"
)

func evaluateRouteHealth(results []ProbeResult, pinnedIP string, routes []ActiveBrowserRoute) *RouteHealthAlert {
	var best *ProbeResult
	for i := range results {
		r := &results[i]
		if r.Error == "" && r.OriginTTFBMs > 0 {
			if best == nil || r.OriginTTFBMs < best.OriginTTFBMs {
				best = r
			}
		}
	}

	findRes := func(ip string) *ProbeResult {
		for i := range results {
			if results[i].IP == ip {
				return &results[i]
			}
		}
		return nil
	}

	if pinnedIP != "" {
		if pr := findRes(pinnedIP); pr != nil {
			if pr.Error != "" {
				return &RouteHealthAlert{
					IP:         pinnedIP,
					Severity:   "critical",
					PillText:   "Unreachable",
					Message:    fmt.Sprintf("Pinned hosts IP %s is unreachable — unpin or switch node", pinnedIP),
					IsHostsPin: true,
				}
			}
			if best != nil && best.IP != pinnedIP && (pr.OriginTTFBMs-best.OriginTTFBMs) >= 45 {
				diff := pr.OriginTTFBMs - best.OriginTTFBMs
				return &RouteHealthAlert{
					IP:         pinnedIP,
					Severity:   "warning",
					PillText:   fmt.Sprintf("%.0f ms slower than best", diff),
					Message:    fmt.Sprintf("Pinned %s is %.0f ms slower than %s", pinnedIP, diff, best.IP),
					IsHostsPin: true,
				}
			}
		}
	}

	for _, rt := range routes {
		res := findRes(rt.IP)
		if res == nil {
			continue
		}
		if res.Error != "" {
			return &RouteHealthAlert{
				IP:         rt.IP,
				Severity:   "critical",
				PillText:   "Unreachable",
				Message:    fmt.Sprintf("%s's node (%s) stopped responding", rt.Browser.Name, rt.IP),
				IsHostsPin: false,
			}
		}
		if best != nil && best.IP != rt.IP && (res.OriginTTFBMs-best.OriginTTFBMs) >= 45 {
			diff := res.OriginTTFBMs - best.OriginTTFBMs
			return &RouteHealthAlert{
				IP:         rt.IP,
				Severity:   "warning",
				PillText:   fmt.Sprintf("%.0f ms slower than best", diff),
				Message:    fmt.Sprintf("%s (%s) is %.0f ms slower than %s", rt.Browser.Name, rt.IP, diff, best.IP),
				IsHostsPin: false,
			}
		}
	}

	return nil
}

func (a *App) setRouteAlert(alert *RouteHealthAlert) {
	a.mu.Lock()
	changed := false
	if (a.routeAlert == nil) != (alert == nil) {
		changed = true
	} else if a.routeAlert != nil && alert != nil && *a.routeAlert != *alert {
		changed = true
	}
	a.routeAlert = alert
	a.mu.Unlock()

	if changed {
		if a.ctx != nil {
			wailsRuntime.EventsEmit(a.ctx, "route:alert", alert)
		}
		a.refreshTrayTooltip()
	}
}

func (a *App) evaluateScannedRouteHealth() {
	pinnedIP := readPinnedIP()

	a.mu.Lock()
	results := append([]ProbeResult(nil), a.lastResults...)
	routes := a.sortedActiveRoutesLocked()
	a.mu.Unlock()

	a.setRouteAlert(evaluateRouteHealth(results, pinnedIP, routes))
}

func (a *App) reconcileHealthMonitor() {
	pinned := readPinnedIP()
	a.mu.Lock()
	hasWatched := len(a.activeRoutes) > 0 || pinned != ""
	if !hasWatched {
		if a.healthCancel != nil {
			a.healthCancel()
			a.healthCancel = nil
		}
		a.mu.Unlock()
		a.setRouteAlert(nil)
		return
	}
	if a.healthCancel != nil || a.ctx == nil {
		a.mu.Unlock()
		return
	}
	hCtx, cancel := context.WithCancel(a.ctx)
	a.healthCancel = cancel
	a.mu.Unlock()

	go func() {
		ticker := time.NewTicker(3 * time.Minute)
		defer ticker.Stop()
		for {
			select {
			case <-hCtx.Done():
				return
			case <-ticker.C:
				a.mu.Lock()
				busy := a.scanning || a.liveCancel != nil
				a.mu.Unlock()
				if !busy {
					a.runRouteHealthCheck(hCtx)
				}
			}
		}
	}()
}

const slowerThresholdMs = 35

func isSlower(fresh ProbeResult, previous *ProbeResult) bool {
	return previous != nil && previous.Error == "" && previous.OriginTTFBMs > 0 && fresh.Error == "" &&
		fresh.OriginTTFBMs-previous.OriginTTFBMs >= slowerThresholdMs
}

// confirmedTest tests a node, and tests it again if it looks slower, so one slow moment doesn't raise a warning.
func confirmedTest(ctx context.Context, previous *ProbeResult, retryAfter time.Duration, test func() ProbeResult) ProbeResult {
	first := test()
	if !isSlower(first, previous) {
		return first
	}
	select {
	case <-ctx.Done():
		return first
	case <-time.After(retryAfter):
	}
	return test()
}

func (a *App) runRouteHealthCheck(ctx context.Context) {
	type target struct {
		ip         string
		label      string
		isHostsPin bool
	}
	pinned := readPinnedIP()
	a.mu.Lock()
	routes := a.sortedActiveRoutesLocked()
	results := append([]ProbeResult(nil), a.lastResults...)
	baseMs := a.baselineMs
	a.mu.Unlock()

	var targets []target
	seen := make(map[string]bool)
	if pinned != "" {
		targets = append(targets, target{ip: pinned, label: "Pinned hosts IP", isHostsPin: true})
		seen[pinned] = true
	}
	for _, r := range routes {
		if !seen[r.IP] {
			targets = append(targets, target{ip: r.IP, label: r.Browser.Name, isHostsPin: false})
			seen[r.IP] = true
		}
	}
	if len(targets) == 0 {
		a.setRouteAlert(nil)
		return
	}

	for _, t := range targets {
		var existing *ProbeResult
		for i := range results {
			if results[i].IP == t.ip {
				existing = &results[i]
				break
			}
		}
		src := []string{"Active Browser"}
		if t.isHostsPin {
			src = []string{"Hosts Pin"}
		}
		isCur := false
		if existing != nil {
			src = existing.Sources
			isCur = existing.IsCurrent
		}
		cand := Candidate{
			IP:        t.ip,
			Sources:   src,
			IsCurrent: isCur,
			IsPinned:  t.isHostsPin,
		}
		fresh := confirmedTest(ctx, existing, 5*time.Second, func() ProbeResult {
			return probeEdgeIP(ctx, cand, baseMs, SampleCount)
		})
		a.mu.Lock()
		scanning := a.scanning
		a.mu.Unlock()
		// A scan that started in the meantime reports its own warnings.
		if ctx.Err() != nil || scanning {
			return
		}
		if fresh.Error != "" {
			a.setRouteAlert(&RouteHealthAlert{
				IP:         t.ip,
				Severity:   "critical",
				PillText:   "Unreachable",
				Message:    fmt.Sprintf("%s (%s) stopped responding — switch node", t.label, t.ip),
				IsHostsPin: t.isHostsPin,
			})
			return
		}
		if isSlower(fresh, existing) {
			delta := fresh.OriginTTFBMs - existing.OriginTTFBMs
			a.setRouteAlert(&RouteHealthAlert{
				IP:         t.ip,
				Severity:   "warning",
				PillText:   fmt.Sprintf("+%.0f ms slower", delta),
				Message:    fmt.Sprintf("%s (%s) degraded to %.0f ms (+%.0f ms)", t.label, t.ip, fresh.OriginTTFBMs, delta),
				IsHostsPin: t.isHostsPin,
			})
			return
		}
	}
	a.evaluateScannedRouteHealth()
}

func (a *App) GetActiveBrowserRoutes() []ActiveBrowserRoute {
	a.mu.Lock()
	defer a.mu.Unlock()
	for id, route := range a.activeRoutes {
		if !isBrowserRunning(route.Browser) {
			delete(a.activeRoutes, id)
		}
	}
	return a.sortedActiveRoutesLocked()
}

func (a *App) sortedActiveRoutesLocked() []ActiveBrowserRoute {
	list := make([]ActiveBrowserRoute, 0, len(a.activeRoutes))
	for _, r := range a.activeRoutes {
		list = append(list, r)
	}
	sort.Slice(list, func(i, j int) bool {
		return list[i].Browser.Name < list[j].Browser.Name
	})
	return list
}

func (a *App) watchActiveBrowserRoutes() {
	ticker := time.NewTicker(3 * time.Second)
	defer ticker.Stop()

	for {
		select {
		case <-a.ctx.Done():
			return
		case <-ticker.C:
			a.mu.Lock()
			if len(a.activeRoutes) == 0 {
				a.watchStarted = false
				a.mu.Unlock()
				return
			}
			changed := false
			for id, route := range a.activeRoutes {
				if !isBrowserRunning(route.Browser) {
					delete(a.activeRoutes, id)
					changed = true
				}
			}
			var snapshot []ActiveBrowserRoute
			if changed {
				snapshot = a.sortedActiveRoutesLocked()
			}
			a.mu.Unlock()

			if changed && a.ctx != nil {
				wailsRuntime.EventsEmit(a.ctx, "browser:routes", snapshot)
				a.reconcileHealthMonitor()
				a.refreshTrayTooltip()
			}
		}
	}
}

func (a *App) PinIP(ip string) (string, error) {
	if err := setPinnedIP(ip); err != nil {
		return readPinnedIP(), err
	}
	pinned := readPinnedIP()
	s := loadSettings()
	if pinned != "" {
		s.PinnedAt = time.Now().Format(time.RFC3339)
		_ = saveSettings(s)
	}
	if a.ctx != nil {
		wailsRuntime.EventsEmit(a.ctx, "hosts:pinned", pinned)
	}
	a.evaluateScannedRouteHealth()
	a.reconcileHealthMonitor()
	return pinned, nil
}

func (a *App) UnpinIP() (string, error) {
	if err := setPinnedIP(""); err != nil {
		return readPinnedIP(), err
	}
	pinned := readPinnedIP()
	if pinned == "" {
		s := loadSettings()
		s.PinnedAt = ""
		_ = saveSettings(s)
	}
	if a.ctx != nil {
		wailsRuntime.EventsEmit(a.ctx, "hosts:pinned", pinned)
	}
	a.evaluateScannedRouteHealth()
	a.reconcileHealthMonitor()
	return pinned, nil
}

func (a *App) LaunchBrowser(browserID string, ip string) (string, error) {
	parsed := net.ParseIP(strings.TrimSpace(ip))
	if parsed == nil || parsed.To4() == nil {
		return "", fmt.Errorf("invalid IPv4 address")
	}
	cleanIP := parsed.To4().String()

	a.mu.Lock()
	browsers := append([]BrowserInfo(nil), a.cachedBrowsers...)
	a.mu.Unlock()
	if len(browsers) == 0 {
		browsers = detectBrowsers()
	}
	var selected *BrowserInfo
	if browserID == "" {
		settings := loadSettings()
		if settings.DefaultBrowserID != "" {
			browserID = settings.DefaultBrowserID
		}
	}
	for i := range browsers {
		if browsers[i].ID == browserID {
			selected = &browsers[i]
			break
		}
	}
	if selected == nil && len(browsers) > 0 {
		selected = &browsers[0]
	}
	if selected == nil {
		return "", fmt.Errorf("selected browser was not found on this system")
	}

	restarted := false
	if isBrowserRunning(*selected) {
		restartLabel := fmt.Sprintf("Restart %s", selected.Name)
		choice, err := wailsRuntime.MessageDialog(a.ctx, wailsRuntime.MessageDialogOptions{
			Type:          wailsRuntime.QuestionDialog,
			Title:         fmt.Sprintf("Restart %s?", selected.Name),
			Message:       fmt.Sprintf("%s is currently running. Chromium browsers only apply custom Akamai node routing when launched fresh.\n\nQuit and relaunch %s with your default profile routed to %s?", selected.Name, selected.Name, cleanIP),
			Buttons:       []string{restartLabel, "Cancel"},
			DefaultButton: restartLabel,
			CancelButton:  "Cancel",
		})
		if err != nil {
			return "", err
		}
		if choice != restartLabel && choice != "Yes" {
			return "canceled", nil
		}
		if err := quitBrowserGracefully(*selected); err != nil {
			return "", err
		}
		restarted = true
	}

	settings := loadSettings()
	if err := launchBrowserWithNode(*selected, cleanIP, settings.HideFlagBanner); err != nil {
		return "", err
	}

	a.mu.Lock()
	a.activeRoutes[selected.ID] = ActiveBrowserRoute{
		Browser:    *selected,
		IP:         cleanIP,
		LaunchedAt: time.Now().Format(time.RFC3339),
	}
	snapshot := a.sortedActiveRoutesLocked()
	startWatcher := !a.watchStarted
	if startWatcher {
		a.watchStarted = true
	}
	a.mu.Unlock()

	if a.ctx != nil {
		wailsRuntime.EventsEmit(a.ctx, "browser:routes", snapshot)
	}
	a.evaluateScannedRouteHealth()
	a.reconcileHealthMonitor()
	a.reconcileAutoRefresh()
	a.refreshTrayTooltip()
	if startWatcher {
		go a.watchActiveBrowserRoutes()
	}

	if restarted {
		return "restarted", nil
	}
	return "launched", nil
}

func (a *App) ClearBrowserOverride(browserID string) (string, error) {
	a.mu.Lock()
	route, hasRoute := a.activeRoutes[browserID]
	browsers := append([]BrowserInfo(nil), a.cachedBrowsers...)
	a.mu.Unlock()

	var target *BrowserInfo
	if hasRoute {
		b := route.Browser
		target = &b
	} else {
		if len(browsers) == 0 {
			browsers = detectBrowsers()
		}
		for i := range browsers {
			if browsers[i].ID == browserID {
				b := browsers[i]
				target = &b
				break
			}
		}
	}
	if target == nil {
		return "", fmt.Errorf("browser not found")
	}

	restarted := false
	if isBrowserRunning(*target) {
		relaunchLabel := fmt.Sprintf("Relaunch %s", target.Name)
		choice, err := wailsRuntime.MessageDialog(a.ctx, wailsRuntime.MessageDialogOptions{
			Type:          wailsRuntime.QuestionDialog,
			Title:         fmt.Sprintf("Reset %s routing?", target.Name),
			Message:       fmt.Sprintf("Quit and relaunch %s with your default profile and normal DNS (no SkyCurrent node override)?", target.Name),
			Buttons:       []string{relaunchLabel, "Cancel"},
			DefaultButton: relaunchLabel,
			CancelButton:  "Cancel",
		})
		if err != nil {
			return "", err
		}
		if choice != relaunchLabel && choice != "Yes" {
			return "canceled", nil
		}
		if err := quitBrowserGracefully(*target); err != nil {
			return "", err
		}
		if err := launchBrowserClean(*target); err != nil {
			return "", err
		}
		restarted = true
	}

	a.mu.Lock()
	delete(a.activeRoutes, target.ID)
	snapshot := a.sortedActiveRoutesLocked()
	a.mu.Unlock()

	if a.ctx != nil {
		wailsRuntime.EventsEmit(a.ctx, "browser:routes", snapshot)
	}
	a.evaluateScannedRouteHealth()
	a.reconcileHealthMonitor()
	a.reconcileAutoRefresh()
	a.refreshTrayTooltip()

	if restarted {
		return "restarted", nil
	}
	return "cleared", nil
}

func (a *App) GetLaunchFlag(ip string) string {
	return fmt.Sprintf(`--host-resolver-rules="MAP %s %s"`, TargetHost, strings.TrimSpace(ip))
}
