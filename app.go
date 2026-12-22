package main

import (
	"context"
	"fmt"
	"net"
	"runtime"
	"sort"
	"strings"
	"sync"
	"time"

	wailsRuntime "github.com/wailsapp/wails/v2/pkg/runtime"
)

var (
	appVersion = "1.0.0"
	appBuild   = "dev"
)

type RouteHealthAlert struct {
	IP         string `json:"ip"`
	Severity   string `json:"severity"` // "warning" or "critical"
	Message    string `json:"message"`
	IsHostsPin bool   `json:"isHostsPin"`
}

type EnvironmentInfo struct {
	Platform           string               `json:"platform"`
	DesktopEnv         string               `json:"desktopEnv"`
	AppVersion         string               `json:"appVersion"`
	AppBuild           string               `json:"appBuild"`
	TargetHost         string               `json:"targetHost"`
	BaselineHost       string               `json:"baselineHost"`
	PinnedIP           string               `json:"pinnedIp"`
	PinnedAt           string               `json:"pinnedAt"`
	HostsPath          string               `json:"hostsPath"`
	Browsers           []BrowserInfo        `json:"browsers"`
	DefaultBrowserID   string               `json:"defaultBrowserId"`
	CustomIPs          []string             `json:"customIps"`
	FavoriteIPs        []string             `json:"favoriteIps"`
	AutoRefreshSeconds int                  `json:"autoRefreshSeconds"`
	HideFlagBanner     bool                 `json:"hideFlagBanner"`
	LaunchAtLogin      bool                 `json:"launchAtLogin"`
	AccentColor        string               `json:"accentColor"`
	ActiveRoutes       []ActiveBrowserRoute `json:"activeRoutes"`
	RouteAlert         *RouteHealthAlert    `json:"routeAlert"`
	SupportsMica       bool                 `json:"supportsMica"`
}

type App struct {
	ctx context.Context

	mu                 sync.Mutex
	scanCancel         context.CancelFunc
	liveCancel         context.CancelFunc
	healthCancel       context.CancelFunc
	autoRefreshCancel  context.CancelFunc
	liveIP             string
	customIPs          []string
	favoriteIPs        []string
	autoRefreshSeconds int
	baselineMs         float64
	lastResults        []ProbeResult
	cachedBrowsers     []BrowserInfo
	locationCache      map[string]string
	routeAlert         *RouteHealthAlert
	scanning           bool
	quitting           bool
	activeRoutes       map[string]ActiveBrowserRoute
	watchStarted       bool
}

type traySnapshot struct {
	Scanning           bool
	BaselineMs         float64
	BestIP             string
	PinnedIP           string
	FavoriteIPs        map[string]bool
	DefaultBrowserName string
	TopPoPs            []ProbeResult
	ActiveRoutes       []ActiveBrowserRoute
	RouteAlert         *RouteHealthAlert
}

func NewApp() *App {
	settings := loadSettings()
	validCustom := make([]string, 0, len(settings.CustomIPs))
	for _, cip := range settings.CustomIPs {
		if parsed := net.ParseIP(strings.TrimSpace(cip)); parsed != nil && parsed.To4() != nil {
			validCustom = append(validCustom, parsed.To4().String())
		}
	}
	validFavs := make([]string, 0, len(settings.FavoriteIPs))
	favSeen := make(map[string]bool)
	for _, fip := range settings.FavoriteIPs {
		if parsed := net.ParseIP(strings.TrimSpace(fip)); parsed != nil && parsed.To4() != nil {
			clean := parsed.To4().String()
			if !favSeen[clean] {
				favSeen[clean] = true
				validFavs = append(validFavs, clean)
			}
		}
	}
	return &App{
		customIPs:          validCustom,
		favoriteIPs:        validFavs,
		autoRefreshSeconds: settings.AutoRefreshSeconds,
		locationCache:      make(map[string]string),
		activeRoutes:       make(map[string]ActiveBrowserRoute),
	}
}

func (a *App) startup(ctx context.Context) {
	a.ctx = ctx
	startPlatformTray(a)
	a.reconcileAutoRefresh()
}

func (a *App) beforeClose(ctx context.Context) bool {
	a.mu.Lock()
	quitting := a.quitting
	a.mu.Unlock()

	if !quitting && (runtime.GOOS == "windows" || runtime.GOOS == "linux") && isPlatformTrayActive() {
		a.StopLiveMonitor()
		wailsRuntime.WindowHide(ctx)
		return true
	}
	return false
}

func (a *App) shutdown(_ context.Context) {
	a.mu.Lock()
	if a.autoRefreshCancel != nil {
		a.autoRefreshCancel()
		a.autoRefreshCancel = nil
	}
	a.mu.Unlock()
	a.StopLiveMonitor()
	stopPlatformTray()
}

func (a *App) QuitApp() {
	a.mu.Lock()
	a.quitting = true
	a.mu.Unlock()
	a.StopLiveMonitor()
	stopPlatformTray()
	if a.ctx != nil {
		wailsRuntime.Quit(a.ctx)
	}
}

func (a *App) getTraySnapshot() traySnapshot {
	a.mu.Lock()
	browsers := append([]BrowserInfo(nil), a.cachedBrowsers...)
	scanning := a.scanning
	baselineMs := a.baselineMs
	resultsCopy := append([]ProbeResult(nil), a.lastResults...)
	routes := a.sortedActiveRoutesLocked()
	favSet := make(map[string]bool, len(a.favoriteIPs))
	for _, fip := range a.favoriteIPs {
		favSet[fip] = true
	}
	var alertCopy *RouteHealthAlert
	if a.routeAlert != nil {
		cp := *a.routeAlert
		alertCopy = &cp
	}
	a.mu.Unlock()

	settings := loadSettings()
	defaultName := ""
	for _, b := range browsers {
		if b.ID == settings.DefaultBrowserID {
			defaultName = b.Name
			break
		}
	}
	if defaultName == "" && len(browsers) > 0 {
		defaultName = browsers[0].Name
	}

	pinnedIP := readPinnedIP()

	activeIPSet := make(map[string]bool, len(routes))
	for _, r := range routes {
		activeIPSet[r.IP] = true
	}

	sortProbeResults(resultsCopy)
	var bestIP string
	seenSubnet := make(map[string]bool)
	pickedIPs := make(map[string]bool)
	var top []ProbeResult
	for _, r := range resultsCopy {
		if r.Error != "" || r.OriginTTFBMs <= 0 {
			continue
		}
		if bestIP == "" {
			bestIP = r.IP
		}
		parts := strings.Split(r.IP, ".")
		prefix := r.IP
		if len(parts) == 4 {
			prefix = parts[0] + "." + parts[1] + "." + parts[2]
		}
		if !seenSubnet[prefix] || r.IP == pinnedIP || favSet[r.IP] || activeIPSet[r.IP] {
			seenSubnet[prefix] = true
			pickedIPs[r.IP] = true
			top = append(top, r)
		}
		if len(top) >= 6 {
			break
		}
	}
	for _, r := range resultsCopy {
		if pickedIPs[r.IP] {
			continue
		}
		if r.IP == pinnedIP || favSet[r.IP] || activeIPSet[r.IP] {
			pickedIPs[r.IP] = true
			top = append(top, r)
		}
	}

	return traySnapshot{
		Scanning:           scanning,
		BaselineMs:         baselineMs,
		BestIP:             bestIP,
		PinnedIP:           pinnedIP,
		FavoriteIPs:        favSet,
		DefaultBrowserName: defaultName,
		TopPoPs:            top,
		ActiveRoutes:       routes,
		RouteAlert:         alertCopy,
	}
}

func (a *App) refreshTrayTooltip() {
	a.mu.Lock()
	routes := a.sortedActiveRoutesLocked()
	resultsCopy := append([]ProbeResult(nil), a.lastResults...)
	alert := a.routeAlert
	a.mu.Unlock()

	if alert != nil {
		updatePlatformTrayTooltip("SkyCurrent — ⚠ " + alert.Message)
		return
	}

	if len(routes) > 0 {
		updatePlatformTrayTooltip(fmt.Sprintf("SkyCurrent — %s → %s", routes[0].Browser.Name, routes[0].IP))
		return
	}

	sortProbeResults(resultsCopy)
	for _, r := range resultsCopy {
		if r.Error == "" && r.OriginTTFBMs > 0 {
			updatePlatformTrayTooltip(fmt.Sprintf("SkyCurrent — Best: %s (%.1f ms)", r.IP, r.OriginTTFBMs))
			return
		}
	}
	updatePlatformTrayTooltip("SkyCurrent")
}

func (a *App) GetEnvironment() EnvironmentInfo {
	browsers := detectBrowsers()
	settings := loadSettings()
	defaultID := settings.DefaultBrowserID
	foundDefault := false
	for _, b := range browsers {
		if b.ID == defaultID {
			foundDefault = true
			break
		}
	}
	if !foundDefault && len(browsers) > 0 {
		defaultID = browsers[0].ID
	}

	pinnedIP := readPinnedIP()
	pinnedAt := ""
	if pinnedIP != "" {
		pinnedAt = settings.PinnedAt
	} else if settings.PinnedAt != "" {
		settings.PinnedAt = ""
		_ = saveSettings(settings)
	}

	detected := detectActiveBrowserRoutes(browsers)
	a.mu.Lock()
	a.cachedBrowsers = append([]BrowserInfo(nil), browsers...)
	for id, route := range detected {
		a.activeRoutes[id] = route
	}
	routesList := a.sortedActiveRoutesLocked()
	customCopy := append([]string(nil), a.customIPs...)
	favCopy := append([]string(nil), a.favoriteIPs...)
	autoRefresh := a.autoRefreshSeconds
	var alertCopy *RouteHealthAlert
	if a.routeAlert != nil {
		cp := *a.routeAlert
		alertCopy = &cp
	}
	startWatcher := len(a.activeRoutes) > 0 && !a.watchStarted
	if startWatcher {
		a.watchStarted = true
	}
	a.mu.Unlock()

	if startWatcher {
		go a.watchActiveBrowserRoutes()
	}
	a.reconcileHealthMonitor()
	a.refreshTrayTooltip()

	return EnvironmentInfo{
		Platform:           runtime.GOOS,
		DesktopEnv:         detectDesktopEnvironment(),
		AppVersion:         appVersion,
		AppBuild:           appBuild,
		TargetHost:         TargetHost,
		BaselineHost:       AWSBaselineHost,
		PinnedIP:           pinnedIP,
		PinnedAt:           pinnedAt,
		HostsPath:          hostsFilePath(),
		Browsers:           browsers,
		DefaultBrowserID:   defaultID,
		CustomIPs:          customCopy,
		FavoriteIPs:        favCopy,
		AutoRefreshSeconds: autoRefresh,
		HideFlagBanner:     settings.HideFlagBanner,
		LaunchAtLogin:      isLaunchAtLoginEnabled(),
		AccentColor:        getSystemAccentColor(),
		ActiveRoutes:       routesList,
		RouteAlert:         alertCopy,
		SupportsMica:       supportsWindowsMica(),
	}
}

func (a *App) SetDefaultBrowser(browserID string) error {
	s := loadSettings()
	s.DefaultBrowserID = strings.TrimSpace(browserID)
	return saveSettings(s)
}

func (a *App) SetHideFlagBanner(hide bool) error {
	s := loadSettings()
	s.HideFlagBanner = hide
	return saveSettings(s)
}

func (a *App) SetLaunchAtLogin(enabled bool) error {
	return setLaunchAtLogin(enabled)
}

func (a *App) RemoveCustomIP(ip string) []string {
	clean := strings.TrimSpace(ip)
	a.mu.Lock()
	filtered := make([]string, 0, len(a.customIPs))
	for _, existing := range a.customIPs {
		if existing != clean {
			filtered = append(filtered, existing)
		}
	}
	a.customIPs = filtered
	out := append([]string(nil), filtered...)
	a.mu.Unlock()

	s := loadSettings()
	s.CustomIPs = out
	_ = saveSettings(s)
	return out
}

func (a *App) ToggleFavoriteIP(ip string) []string {
	parsed := net.ParseIP(strings.TrimSpace(ip))
	if parsed == nil || parsed.To4() == nil {
		a.mu.Lock()
		defer a.mu.Unlock()
		return append([]string(nil), a.favoriteIPs...)
	}
	clean := parsed.To4().String()

	a.mu.Lock()
	found := false
	next := make([]string, 0, len(a.favoriteIPs)+1)
	for _, existing := range a.favoriteIPs {
		if existing == clean {
			found = true
			continue
		}
		next = append(next, existing)
	}
	if !found {
		next = append(next, clean)
	}
	a.favoriteIPs = next
	out := append([]string(nil), next...)
	a.mu.Unlock()

	s := loadSettings()
	s.FavoriteIPs = out
	_ = saveSettings(s)
	return out
}

func (a *App) ClearFavoriteIPs() []string {
	a.mu.Lock()
	a.favoriteIPs = nil
	a.mu.Unlock()

	s := loadSettings()
	s.FavoriteIPs = nil
	_ = saveSettings(s)
	return []string{}
}

func (a *App) SetAutoRefreshInterval(seconds int) error {
	if seconds < 0 {
		seconds = 0
	}
	a.mu.Lock()
	a.autoRefreshSeconds = seconds
	a.mu.Unlock()

	s := loadSettings()
	s.AutoRefreshSeconds = seconds
	err := saveSettings(s)
	a.reconcileAutoRefresh()
	return err
}

func (a *App) reconcileAutoRefresh() {
	a.mu.Lock()
	if a.autoRefreshCancel != nil {
		a.autoRefreshCancel()
		a.autoRefreshCancel = nil
	}
	seconds := a.autoRefreshSeconds
	ctx := a.ctx
	if seconds <= 0 || ctx == nil {
		a.mu.Unlock()
		return
	}
	loopCtx, cancel := context.WithCancel(ctx)
	a.autoRefreshCancel = cancel
	a.mu.Unlock()

	go func() {
		ticker := time.NewTicker(time.Duration(seconds) * time.Second)
		defer ticker.Stop()
		for {
			select {
			case <-loopCtx.Done():
				return
			case <-ticker.C:
				a.mu.Lock()
				busy := a.scanning || a.liveIP != ""
				appCtx := a.ctx
				a.mu.Unlock()
				if !busy && appCtx != nil {
					wailsRuntime.EventsEmit(appCtx, "menu:scan")
				}
			}
		}
	}()
}

func (a *App) fetchLocationsAsync(ips []string) {
	a.mu.Lock()
	missing := make([]string, 0, len(ips))
	for _, ip := range ips {
		if _, ok := a.locationCache[ip]; !ok {
			missing = append(missing, ip)
		}
	}
	a.mu.Unlock()

	if len(missing) == 0 {
		return
	}

	go func() {
		ctx := a.ctx
		if ctx == nil {
			ctx = context.Background()
		}
		found := lookupLocations(ctx, missing)
		if len(found) == 0 {
			return
		}
		a.mu.Lock()
		for ip, loc := range found {
			a.locationCache[ip] = loc
		}
		for i := range a.lastResults {
			if loc, ok := a.locationCache[a.lastResults[i].IP]; ok && loc != "" {
				a.lastResults[i].Location = loc
			}
		}
		a.mu.Unlock()

		if a.ctx != nil {
			wailsRuntime.EventsEmit(a.ctx, "scan:locations", found)
		}
	}()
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
				a.setRouteAlert(&RouteHealthAlert{
					IP:         pinnedIP,
					Severity:   "critical",
					Message:    fmt.Sprintf("Pinned hosts IP %s is unreachable — unpin or switch PoP", pinnedIP),
					IsHostsPin: true,
				})
				return
			}
			if best != nil && best.IP != pinnedIP && (pr.OriginTTFBMs-best.OriginTTFBMs) >= 45 {
				a.setRouteAlert(&RouteHealthAlert{
					IP:         pinnedIP,
					Severity:   "warning",
					Message:    fmt.Sprintf("Pinned %s is %.0f ms slower than %s", pinnedIP, pr.OriginTTFBMs-best.OriginTTFBMs, best.IP),
					IsHostsPin: true,
				})
				return
			}
		}
	}

	for _, rt := range routes {
		res := findRes(rt.IP)
		if res == nil {
			continue
		}
		if res.Error != "" {
			a.setRouteAlert(&RouteHealthAlert{
				IP:         rt.IP,
				Severity:   "critical",
				Message:    fmt.Sprintf("%s's PoP (%s) stopped responding", rt.Browser.Name, rt.IP),
				IsHostsPin: false,
			})
			return
		}
		if best != nil && best.IP != rt.IP && (res.OriginTTFBMs-best.OriginTTFBMs) >= 45 {
			a.setRouteAlert(&RouteHealthAlert{
				IP:         rt.IP,
				Severity:   "warning",
				Message:    fmt.Sprintf("%s (%s) is %.0f ms slower than %s", rt.Browser.Name, rt.IP, res.OriginTTFBMs-best.OriginTTFBMs, best.IP),
				IsHostsPin: false,
			})
			return
		}
	}

	a.setRouteAlert(nil)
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
		fresh := probeEdgeIP(ctx, Candidate{
			IP:        t.ip,
			Sources:   src,
			IsCurrent: isCur,
			IsPinned:  t.isHostsPin,
		}, baseMs, 2)
		if ctx.Err() != nil {
			return
		}
		if fresh.Error != "" {
			a.setRouteAlert(&RouteHealthAlert{
				IP:         t.ip,
				Severity:   "critical",
				Message:    fmt.Sprintf("%s (%s) stopped responding — switch PoP", t.label, t.ip),
				IsHostsPin: t.isHostsPin,
			})
			return
		}
		if existing != nil && existing.Error == "" && existing.OriginTTFBMs > 0 && (fresh.OriginTTFBMs-existing.OriginTTFBMs) >= 35 {
			a.setRouteAlert(&RouteHealthAlert{
				IP:         t.ip,
				Severity:   "warning",
				Message:    fmt.Sprintf("%s (%s) degraded to %.0f ms (+%.0f ms)", t.label, t.ip, fresh.OriginTTFBMs, fresh.OriginTTFBMs-existing.OriginTTFBMs),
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

func (a *App) RunScan() (ScanSummary, error) {
	a.StopLiveMonitor()

	a.mu.Lock()
	if a.scanCancel != nil {
		a.scanCancel()
	}
	scanCtx, cancel := context.WithCancel(a.ctx)
	a.scanCancel = cancel
	a.scanning = true
	a.lastResults = nil
	customCopy := append([]string(nil), a.customIPs...)
	favoriteCopy := append([]string(nil), a.favoriteIPs...)
	activeIPs := make([]string, 0, len(a.activeRoutes))
	for _, r := range a.activeRoutes {
		activeIPs = append(activeIPs, r.IP)
	}
	a.mu.Unlock()

	defer func() {
		a.mu.Lock()
		a.scanning = false
		if a.scanCancel != nil {
			cancel()
		}
		a.mu.Unlock()
	}()

	pinnedIP := readPinnedIP()
	emit := func(event string, data any) {
		if a.ctx != nil {
			wailsRuntime.EventsEmit(a.ctx, event, data)
		}
	}

	emit("scan:progress", ScanProgress{
		Phase:   "discover",
		Message: "Measuring AWS Tokyo baseline and discovering Akamai PoPs...",
	})

	var baseline BaselineResult
	var candidates []Candidate
	var currentIPs []string

	var initWG sync.WaitGroup
	initWG.Add(2)
	go func() {
		defer initWG.Done()
		baseline = probeAWSBaseline(scanCtx)
	}()
	go func() {
		defer initWG.Done()
		candidates, currentIPs = discoverCandidates(scanCtx, pinnedIP, customCopy, activeIPs, favoriteCopy)
	}()
	initWG.Wait()

	if scanCtx.Err() != nil {
		return ScanSummary{}, scanCtx.Err()
	}

	a.mu.Lock()
	a.baselineMs = baseline.TTFBMs
	a.mu.Unlock()

	emit("scan:baseline", baseline)

	total := len(candidates)
	candIPs := make([]string, 0, total)
	for _, c := range candidates {
		candIPs = append(candIPs, c.IP)
	}
	a.fetchLocationsAsync(candIPs)

	emit("scan:progress", ScanProgress{
		Phase:     "probe",
		Completed: 0,
		Total:     total,
		Message:   fmt.Sprintf("Benchmarking %d Akamai edge IPs...", total),
	})

	results := make([]ProbeResult, 0, total)
	var resMu sync.Mutex
	sem := make(chan struct{}, 2) // Keep concurrency low to avoid self-induced jitter
	var probeWG sync.WaitGroup
	completed := 0

	for _, cand := range candidates {
		cand := cand
		probeWG.Add(1)
		go func() {
			defer probeWG.Done()
			select {
			case sem <- struct{}{}:
			case <-scanCtx.Done():
				return
			}
			defer func() { <-sem }()

			r := probeEdgeIP(scanCtx, cand, baseline.TTFBMs, 3)

			a.mu.Lock()
			if loc, ok := a.locationCache[r.IP]; ok {
				r.Location = loc
			}
			a.mu.Unlock()

			resMu.Lock()
			results = append(results, r)
			completed++
			doneCount := completed
			resMu.Unlock()

			emit("scan:result", r)
			emit("scan:progress", ScanProgress{
				Phase:     "probe",
				Completed: doneCount,
				Total:     total,
				Message:   fmt.Sprintf("Tested %d of %d PoPs...", doneCount, total),
			})
		}()
	}

	probeWG.Wait()

	if scanCtx.Err() != nil {
		return ScanSummary{}, scanCtx.Err()
	}

	sortProbeResults(results)

	a.mu.Lock()
	for i := range results {
		if loc, ok := a.locationCache[results[i].IP]; ok && loc != "" {
			results[i].Location = loc
		}
	}
	a.lastResults = append([]ProbeResult(nil), results...)
	a.mu.Unlock()
	a.evaluateScannedRouteHealth()
	a.reconcileHealthMonitor()
	a.reconcileAutoRefresh()
	a.refreshTrayTooltip()

	summary := ScanSummary{
		Baseline:   baseline,
		CurrentIPs: currentIPs,
		PinnedIP:   pinnedIP,
		Results:    results,
		ScannedAt:  time.Now().Format("3:04:05 PM"),
	}

	emit("scan:progress", ScanProgress{
		Phase:     "done",
		Completed: total,
		Total:     total,
		Message:   fmt.Sprintf("Finished testing %d Akamai PoPs", total),
	})

	return summary, nil
}

func (a *App) RetestIP(ip string, sources []string, isCurrent bool) (ProbeResult, error) {
	parsed := net.ParseIP(strings.TrimSpace(ip))
	if parsed == nil || parsed.To4() == nil {
		return ProbeResult{}, fmt.Errorf("invalid IPv4 address")
	}
	cleanIP := parsed.To4().String()

	a.mu.Lock()
	baselineMs := a.baselineMs
	a.mu.Unlock()

	if baselineMs == 0 {
		b := probeAWSBaseline(a.ctx)
		baselineMs = b.TTFBMs
		a.mu.Lock()
		a.baselineMs = baselineMs
		a.mu.Unlock()
	}

	cand := Candidate{
		IP:        cleanIP,
		Sources:   sources,
		IsCurrent: isCurrent,
		IsPinned:  readPinnedIP() == cleanIP,
	}
	if len(cand.Sources) == 0 {
		cand.Sources = []string{"Custom"}
	}

	res := probeEdgeIP(a.ctx, cand, baselineMs, 5)
	a.mu.Lock()
	if loc, ok := a.locationCache[res.IP]; ok {
		res.Location = loc
	}
	replaced := false
	for i := range a.lastResults {
		if a.lastResults[i].IP == res.IP {
			a.lastResults[i] = res
			replaced = true
			break
		}
	}
	if !replaced {
		a.lastResults = append(a.lastResults, res)
	}
	a.mu.Unlock()
	a.evaluateScannedRouteHealth()
	a.refreshTrayTooltip()
	return res, nil
}

func (a *App) AddAndTestIP(ip string) (ProbeResult, error) {
	parsed := net.ParseIP(strings.TrimSpace(ip))
	if parsed == nil || parsed.To4() == nil {
		return ProbeResult{}, fmt.Errorf("please enter a valid IPv4 address (e.g. 23.214.22.232)")
	}
	cleanIP := parsed.To4().String()

	a.mu.Lock()
	exists := false
	for _, existing := range a.customIPs {
		if existing == cleanIP {
			exists = true
			break
		}
	}
	if !exists {
		a.customIPs = append(a.customIPs, cleanIP)
	}
	customSnap := append([]string(nil), a.customIPs...)
	a.mu.Unlock()

	s := loadSettings()
	s.CustomIPs = customSnap
	_ = saveSettings(s)

	a.fetchLocationsAsync([]string{cleanIP})
	return a.RetestIP(cleanIP, []string{"Custom"}, false)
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
			Message:       fmt.Sprintf("%s is currently running. Chromium browsers only apply custom Akamai PoP routing when launched fresh.\n\nQuit and relaunch %s with your default profile routed to %s?", selected.Name, selected.Name, cleanIP),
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
	if err := launchBrowserWithPoP(*selected, cleanIP, settings.HideFlagBanner); err != nil {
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
			Message:       fmt.Sprintf("Quit and relaunch %s with your default profile and normal DNS (no SkyCurrent PoP override)?", target.Name),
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

func (a *App) StartLiveMonitor(ip string) error {
	parsed := net.ParseIP(strings.TrimSpace(ip))
	if parsed == nil || parsed.To4() == nil {
		return fmt.Errorf("invalid IPv4 address")
	}
	cleanIP := parsed.To4().String()

	a.mu.Lock()
	if a.liveCancel != nil {
		a.liveCancel()
	}
	liveCtx, cancel := context.WithCancel(a.ctx)
	a.liveCancel = cancel
	a.liveIP = cleanIP
	a.mu.Unlock()

	go runLiveMonitorLoop(liveCtx, a.ctx, cleanIP)
	return nil
}

func (a *App) StopLiveMonitor() {
	a.mu.Lock()
	if a.liveCancel != nil {
		a.liveCancel()
		a.liveCancel = nil
	}
	a.liveIP = ""
	a.mu.Unlock()
}

func sortProbeResults(results []ProbeResult) {
	sort.Slice(results, func(i, j int) bool {
		errI := results[i].Error != ""
		errJ := results[j].Error != ""
		if errI != errJ {
			return !errI
		}
		if results[i].OriginTTFBMs != results[j].OriginTTFBMs {
			return results[i].OriginTTFBMs < results[j].OriginTTFBMs
		}
		return results[i].EdgePingMs < results[j].EdgePingMs
	})
}
