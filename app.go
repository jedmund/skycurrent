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

type EnvironmentInfo struct {
	Platform         string               `json:"platform"`
	AppVersion       string               `json:"appVersion"`
	AppBuild         string               `json:"appBuild"`
	TargetHost       string               `json:"targetHost"`
	BaselineHost     string               `json:"baselineHost"`
	PinnedIP         string               `json:"pinnedIp"`
	HostsPath        string               `json:"hostsPath"`
	Browsers         []BrowserInfo        `json:"browsers"`
	DefaultBrowserID string               `json:"defaultBrowserId"`
	ActiveRoutes     []ActiveBrowserRoute `json:"activeRoutes"`
	SupportsMica     bool                 `json:"supportsMica"`
}

type App struct {
	ctx context.Context

	mu           sync.Mutex
	scanCancel   context.CancelFunc
	liveCancel   context.CancelFunc
	liveIP       string
	customIPs    []string
	baselineMs   float64
	lastResults    []ProbeResult
	cachedBrowsers []BrowserInfo
	scanning       bool
	quitting       bool
	activeRoutes   map[string]ActiveBrowserRoute
	watchStarted   bool
}

type traySnapshot struct {
	Scanning           bool
	BaselineMs         float64
	BestIP             string
	PinnedIP           string
	DefaultBrowserName string
	TopPoPs            []ProbeResult
	ActiveRoutes       []ActiveBrowserRoute
}

func NewApp() *App {
	return &App{
		activeRoutes: make(map[string]ActiveBrowserRoute),
	}
}

func (a *App) startup(ctx context.Context) {
	a.ctx = ctx
	startPlatformTray(a)
}

func (a *App) beforeClose(ctx context.Context) bool {
	a.mu.Lock()
	quitting := a.quitting
	a.mu.Unlock()

	if !quitting && runtime.GOOS == "windows" && isPlatformTrayActive() {
		a.StopLiveMonitor()
		wailsRuntime.WindowHide(ctx)
		return true
	}
	return false
}

func (a *App) shutdown(_ context.Context) {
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
		if !seenSubnet[prefix] || r.IP == pinnedIP || activeIPSet[r.IP] {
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
		if r.IP == pinnedIP || activeIPSet[r.IP] {
			pickedIPs[r.IP] = true
			top = append(top, r)
		}
	}

	return traySnapshot{
		Scanning:           scanning,
		BaselineMs:         baselineMs,
		BestIP:             bestIP,
		PinnedIP:           pinnedIP,
		DefaultBrowserName: defaultName,
		TopPoPs:            top,
		ActiveRoutes:       routes,
	}
}

func (a *App) refreshTrayTooltip() {
	a.mu.Lock()
	routes := a.sortedActiveRoutesLocked()
	resultsCopy := append([]ProbeResult(nil), a.lastResults...)
	a.mu.Unlock()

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

	detected := detectActiveBrowserRoutes(browsers)
	a.mu.Lock()
	a.cachedBrowsers = append([]BrowserInfo(nil), browsers...)
	for id, route := range detected {
		a.activeRoutes[id] = route
	}
	routesList := a.sortedActiveRoutesLocked()
	startWatcher := len(a.activeRoutes) > 0 && !a.watchStarted
	if startWatcher {
		a.watchStarted = true
	}
	a.mu.Unlock()

	if startWatcher {
		go a.watchActiveBrowserRoutes()
	}
	a.refreshTrayTooltip()

	return EnvironmentInfo{
		Platform:         runtime.GOOS,
		AppVersion:       appVersion,
		AppBuild:         appBuild,
		TargetHost:       TargetHost,
		BaselineHost:     AWSBaselineHost,
		PinnedIP:         readPinnedIP(),
		HostsPath:        hostsFilePath(),
		Browsers:         browsers,
		DefaultBrowserID: defaultID,
		ActiveRoutes:     routesList,
		SupportsMica:     supportsWindowsMica(),
	}
}

func (a *App) SetDefaultBrowser(browserID string) error {
	s := loadSettings()
	s.DefaultBrowserID = strings.TrimSpace(browserID)
	return saveSettings(s)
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
		candidates, currentIPs = discoverCandidates(scanCtx, pinnedIP, customCopy, activeIPs)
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
	a.lastResults = append([]ProbeResult(nil), results...)
	a.mu.Unlock()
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
	a.mu.Unlock()

	return a.RetestIP(cleanIP, []string{"Custom"}, false)
}

func (a *App) PinIP(ip string) (string, error) {
	if err := setPinnedIP(ip); err != nil {
		return readPinnedIP(), err
	}
	pinned := readPinnedIP()
	if a.ctx != nil {
		wailsRuntime.EventsEmit(a.ctx, "hosts:pinned", pinned)
	}
	return pinned, nil
}

func (a *App) UnpinIP() (string, error) {
	if err := setPinnedIP(""); err != nil {
		return readPinnedIP(), err
	}
	pinned := readPinnedIP()
	if a.ctx != nil {
		wailsRuntime.EventsEmit(a.ctx, "hosts:pinned", pinned)
	}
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

	if err := launchBrowserWithPoP(*selected, cleanIP); err != nil {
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
	a.refreshTrayTooltip()
	if startWatcher {
		go a.watchActiveBrowserRoutes()
	}

	if restarted {
		return "restarted", nil
	}
	return "launched", nil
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
