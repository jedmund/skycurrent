package main

import (
	"context"
	"fmt"
	"net"
	"strings"
	"sync"
	"time"

	wailsRuntime "github.com/wailsapp/wails/v2/pkg/runtime"
)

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
		Message: "Measuring AWS Tokyo baseline and discovering Akamai nodes...",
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

			r := probeEdgeIP(scanCtx, cand, baseline.TTFBMs, SampleCount)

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
				Message:   fmt.Sprintf("Tested %d of %d nodes...", doneCount, total),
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
		Message:   fmt.Sprintf("Finished testing %d Akamai nodes", total),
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

	cand := Candidate{
		IP:        cleanIP,
		Sources:   sources,
		IsCurrent: isCurrent,
		IsPinned:  readPinnedIP() == cleanIP,
	}
	if len(cand.Sources) == 0 {
		cand.Sources = []string{"Custom"}
	}

	// Measure Tokyo again too, so "vs Tokyo" compares times taken together.
	tokyo := make(chan BaselineResult, 1)
	go func() { tokyo <- probeAWSBaseline(a.ctx) }()
	res := probeEdgeIP(a.ctx, cand, baselineMs, SampleCount)
	baseline := <-tokyo

	a.mu.Lock()
	if loc, ok := a.locationCache[res.IP]; ok {
		res.Location = loc
	}
	// A scan that started in the meantime has its own results.
	if a.scanning {
		a.mu.Unlock()
		return res, nil
	}
	freshBaseline := baseline.Error == "" && baseline.TTFBMs > 0
	if freshBaseline {
		a.baselineMs = baseline.TTFBMs
	}
	a.lastResults = mergeResult(a.lastResults, res)
	a.mu.Unlock()

	if freshBaseline && a.ctx != nil {
		wailsRuntime.EventsEmit(a.ctx, "scan:baseline", baseline)
	}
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
