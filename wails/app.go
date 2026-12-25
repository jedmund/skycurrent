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
	PillText   string `json:"pillText"`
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
	midScanResults     []ProbeResult // nodes tested by hand while a scan runs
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
	TopNodes           []ProbeResult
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

	bestIP, top := selectTrayTopNodes(resultsCopy, pinnedIP, favSet, activeIPSet)

	return traySnapshot{
		Scanning:           scanning,
		BaselineMs:         baselineMs,
		BestIP:             bestIP,
		PinnedIP:           pinnedIP,
		FavoriteIPs:        favSet,
		DefaultBrowserName: defaultName,
		TopNodes:           top,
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

func selectTrayTopNodes(
	results []ProbeResult,
	pinnedIP string,
	favSet map[string]bool,
	activeIPSet map[string]bool,
) (string, []ProbeResult) {
	sorted := append([]ProbeResult(nil), results...)
	sortProbeResults(sorted)

	var bestIP string
	seenSubnet := make(map[string]bool)
	pickedIPs := make(map[string]bool)
	var top []ProbeResult
	for _, r := range sorted {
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
	for _, r := range sorted {
		if pickedIPs[r.IP] {
			continue
		}
		if r.IP == pinnedIP || favSet[r.IP] || activeIPSet[r.IP] {
			pickedIPs[r.IP] = true
			top = append(top, r)
		}
	}
	return bestIP, top
}

// mergeResult adds or replaces a node's result. A failed test doesn't replace an earlier good one.
func mergeResult(results []ProbeResult, res ProbeResult) []ProbeResult {
	for i := range results {
		if results[i].IP == res.IP {
			if res.Error == "" || results[i].Error != "" {
				results[i] = res
			}
			return results
		}
	}
	return append(results, res)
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
