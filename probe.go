package main

import (
	"context"
	"crypto/tls"
	"encoding/json"
	"fmt"
	"io"
	"math"
	"net"
	"net/http"
	"net/http/httptrace"
	"sort"
	"strings"
	"sync"
	"time"

	wailsRuntime "github.com/wailsapp/wails/v2/pkg/runtime"
)

const (
	TargetHost      = "game.granbluefantasy.jp"
	AWSBaselineHost = "dynamodb.ap-northeast-1.amazonaws.com"
	ProbePathPrefix = "/r?t="
)

type Candidate struct {
	IP        string   `json:"ip"`
	Sources   []string `json:"sources"`
	IsCurrent bool     `json:"isCurrent"`
	IsPinned  bool     `json:"isPinned"`
}

type ProbeResult struct {
	IP                string    `json:"ip"`
	Sources           []string  `json:"sources"`
	IsCurrent         bool      `json:"isCurrent"`
	IsPinned          bool      `json:"isPinned"`
	Location          string    `json:"location,omitempty"`
	EdgePingMs        float64   `json:"edgePingMs"`
	TLSMs             float64   `json:"tlsMs"`
	OriginTTFBMs      float64   `json:"originTtfbMs"`
	MinTTFBMs         float64   `json:"minTtfbMs"`
	MaxTTFBMs         float64   `json:"maxTtfbMs"`
	JitterMs          float64   `json:"jitterMs"`
	DeltaVsBaselineMs float64   `json:"deltaVsBaselineMs"`
	OriginVerified    bool      `json:"originVerified"`
	StatusCode        int       `json:"statusCode"`
	AkamaiGRN         string    `json:"akamaiGrn"`
	Samples           []float64 `json:"samples"`
	Error             string    `json:"error,omitempty"`
}

type BaselineResult struct {
	Host   string  `json:"host"`
	IP     string  `json:"ip"`
	TCPMs  float64 `json:"tcpMs"`
	TTFBMs float64 `json:"ttfbMs"`
	Error  string  `json:"error,omitempty"`
}

type ScanSummary struct {
	Baseline   BaselineResult `json:"baseline"`
	CurrentIPs []string       `json:"currentIps"`
	PinnedIP   string         `json:"pinnedIp"`
	Results    []ProbeResult  `json:"results"`
	ScannedAt  string         `json:"scannedAt"`
}

type ScanProgress struct {
	Phase     string `json:"phase"`
	Completed int    `json:"completed"`
	Total     int    `json:"total"`
	Message   string `json:"message"`
}

type LiveSample struct {
	IP         string  `json:"ip"`
	TTFBMs     float64 `json:"ttfbMs"`
	EdgePingMs float64 `json:"edgePingMs"`
	Timestamp  string  `json:"timestamp"`
	Seq        int     `json:"seq"`
	Error      string  `json:"error,omitempty"`
}

type ecsRegion struct {
	Label  string
	Subnet string
}

var regionalECSSubnets = []ecsRegion{
	{Label: "DoH Tokyo", Subnet: "133.242.0.0/24"},
	{Label: "DoH US West", Subnet: "54.244.0.0/24"},
	{Label: "DoH Europe", Subnet: "18.130.0.0/24"},
}

type dohResponse struct {
	Status int `json:"Status"`
	Answer []struct {
		Type int    `json:"type"`
		Data string `json:"data"`
	} `json:"Answer"`
}

func queryGoogleDoH(ctx context.Context, host string, subnet string) ([]string, error) {
	u := fmt.Sprintf("https://dns.google/resolve?name=%s&type=A", host)
	if subnet != "" {
		u += "&edns_client_subnet=" + subnet
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Accept", "application/dns-json")

	client := &http.Client{Timeout: 5 * time.Second}
	resp, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()

	var parsed dohResponse
	if err := json.NewDecoder(resp.Body).Decode(&parsed); err != nil {
		return nil, err
	}
	var ips []string
	for _, ans := range parsed.Answer {
		if ans.Type == 1 && net.ParseIP(ans.Data) != nil {
			ips = append(ips, ans.Data)
		}
	}
	return ips, nil
}

func queryDNSServer(ctx context.Context, serverAddr string, host string) ([]string, error) {
	r := &net.Resolver{
		PreferGo: true,
		Dial: func(dialCtx context.Context, network, address string) (net.Conn, error) {
			d := net.Dialer{Timeout: 3 * time.Second}
			return d.DialContext(dialCtx, "udp", serverAddr)
		},
	}
	lookupCtx, cancel := context.WithTimeout(ctx, 4*time.Second)
	defer cancel()

	addrs, err := r.LookupIP(lookupCtx, "ip4", host)
	if err != nil {
		return nil, err
	}
	ips := make([]string, 0, len(addrs))
	for _, ip := range addrs {
		if v4 := ip.To4(); v4 != nil {
			ips = append(ips, v4.String())
		}
	}
	return ips, nil
}

func querySystemDNS(ctx context.Context, host string) ([]string, error) {
	lookupCtx, cancel := context.WithTimeout(ctx, 4*time.Second)
	defer cancel()

	addrs, err := net.DefaultResolver.LookupIP(lookupCtx, "ip4", host)
	if err != nil {
		return nil, err
	}
	ips := make([]string, 0, len(addrs))
	for _, ip := range addrs {
		if v4 := ip.To4(); v4 != nil {
			ips = append(ips, v4.String())
		}
	}
	return ips, nil
}

func discoverCandidates(ctx context.Context, pinnedIP string, customIPs []string, activeBrowserIPs []string, favoriteIPs []string) ([]Candidate, []string) {
	type discoveryHit struct {
		source    string
		ips       []string
		isCurrent bool
	}

	var mu sync.Mutex
	var hits []discoveryHit
	var wg sync.WaitGroup

	addHit := func(source string, ips []string, isCurrent bool) {
		if len(ips) == 0 {
			return
		}
		mu.Lock()
		hits = append(hits, discoveryHit{source: source, ips: ips, isCurrent: isCurrent})
		mu.Unlock()
	}

	// 1. System DNS
	wg.Add(1)
	go func() {
		defer wg.Done()
		if ips, err := querySystemDNS(ctx, TargetHost); err == nil {
			addHit("System DNS", ips, true)
		}
	}()

	// 2. Diverse public DNS resolvers (Akamai maps edge clusters per resolver)
	publicResolvers := []struct {
		label string
		addr  string
	}{
		{"Cloudflare", "1.1.1.1:53"},
		{"Google DNS", "8.8.8.8:53"},
		{"Quad9", "9.9.9.9:53"},
		{"OpenDNS", "208.67.222.222:53"},
		{"Level3", "4.2.2.1:53"},
		{"AdGuard", "94.140.14.14:53"},
		{"ControlD", "76.76.2.0:53"},
		{"Quad101", "101.101.101.101:53"},
		{"CleanBrowsing", "185.228.168.9:53"},
		{"Verisign", "64.6.64.6:53"},
	}
	for _, res := range publicResolvers {
		res := res
		wg.Add(1)
		go func() {
			defer wg.Done()
			if ips, err := queryDNSServer(ctx, res.addr, TargetHost); err == nil {
				addHit(res.label, ips, false)
			}
		}()
	}

	// 3. Regional Akamai PoPs via Google DoH ECS
	for _, region := range regionalECSSubnets {
		region := region
		wg.Add(1)
		go func() {
			defer wg.Done()
			if ips, err := queryGoogleDoH(ctx, TargetHost, region.Subnet); err == nil {
				addHit(region.Label, ips, false)
			}
		}()
	}

	wg.Wait()

	byIP := make(map[string]*Candidate)
	sourceSeen := make(map[string]map[string]bool)
	var currentIPs []string

	ensure := func(ip string) *Candidate {
		c, ok := byIP[ip]
		if !ok {
			c = &Candidate{IP: ip}
			byIP[ip] = c
			sourceSeen[ip] = make(map[string]bool)
		}
		return c
	}

	addSource := func(ip, src string) {
		if !sourceSeen[ip][src] {
			sourceSeen[ip][src] = true
			byIP[ip].Sources = append(byIP[ip].Sources, src)
		}
	}

	for _, h := range hits {
		for _, ip := range h.ips {
			c := ensure(ip)
			addSource(ip, h.source)
			if h.isCurrent {
				c.IsCurrent = true
				currentIPs = append(currentIPs, ip)
			}
		}
	}

	if pinnedIP != "" && net.ParseIP(pinnedIP) != nil {
		c := ensure(pinnedIP)
		c.IsPinned = true
		addSource(pinnedIP, "Hosts Pin")
	}

	for _, cip := range customIPs {
		cip = strings.TrimSpace(cip)
		if ip := net.ParseIP(cip); ip != nil && ip.To4() != nil {
			ensure(ip.To4().String())
			addSource(ip.To4().String(), "Custom")
		}
	}

	for _, bip := range activeBrowserIPs {
		bip = strings.TrimSpace(bip)
		if ip := net.ParseIP(bip); ip != nil && ip.To4() != nil {
			clean := ip.To4().String()
			if _, exists := byIP[clean]; !exists {
				ensure(clean)
				addSource(clean, "Active Browser")
			}
		}
	}

	for _, fip := range favoriteIPs {
		fip = strings.TrimSpace(fip)
		if ip := net.ParseIP(fip); ip != nil && ip.To4() != nil {
			clean := ip.To4().String()
			if _, exists := byIP[clean]; !exists {
				ensure(clean)
				addSource(clean, "Favorite")
			}
		}
	}

	candidates := make([]Candidate, 0, len(byIP))
	for _, c := range byIP {
		sortSources(c.Sources)
		candidates = append(candidates, *c)
	}

	sort.Slice(candidates, func(i, j int) bool {
		if candidates[i].IsCurrent != candidates[j].IsCurrent {
			return candidates[i].IsCurrent
		}
		if candidates[i].IsPinned != candidates[j].IsPinned {
			return candidates[i].IsPinned
		}
		return candidates[i].IP < candidates[j].IP
	})

	sort.Strings(currentIPs)
	currentIPs = dedupeStrings(currentIPs)
	return candidates, currentIPs
}

func sortSources(sources []string) {
	priority := func(s string) int {
		switch {
		case s == "System DNS":
			return 0
		case s == "Hosts Pin":
			return 1
		case s == "Active Browser":
			return 2
		case s == "Favorite":
			return 3
		case s == "Custom":
			return 4
		case !strings.HasPrefix(s, "DoH "):
			return 5
		default:
			return 6
		}
	}
	sort.Slice(sources, func(i, j int) bool {
		pi, pj := priority(sources[i]), priority(sources[j])
		if pi != pj {
			return pi < pj
		}
		return sources[i] < sources[j]
	})
}

func dedupeStrings(in []string) []string {
	seen := make(map[string]bool, len(in))
	out := make([]string, 0, len(in))
	for _, s := range in {
		if !seen[s] {
			seen[s] = true
			out = append(out, s)
		}
	}
	return out
}

func probeAWSBaseline(ctx context.Context) BaselineResult {
	res := BaselineResult{Host: AWSBaselineHost}

	transport := &http.Transport{
		DialContext: (&net.Dialer{
			Timeout:   5 * time.Second,
			KeepAlive: 15 * time.Second,
		}).DialContext,
		ForceAttemptHTTP2:   true,
		MaxIdleConns:        2,
		IdleConnTimeout:     15 * time.Second,
		TLSHandshakeTimeout: 5 * time.Second,
	}
	defer transport.CloseIdleConnections()

	client := &http.Client{
		Transport: transport,
		Timeout:   8 * time.Second,
	}

	var warmSamples []float64
	url := "https://" + AWSBaselineHost + "/"

	for i := 0; i < 4; i++ {
		var connStart, wroteReq time.Time
		var tcpMs, ttfbMs float64
		var remoteIP string

		trace := &httptrace.ClientTrace{
			ConnectStart: func(_, _ string) {
				connStart = time.Now()
			},
			ConnectDone: func(_, addr string, err error) {
				if err == nil && !connStart.IsZero() {
					tcpMs = msSince(connStart)
					host, _, splitErr := net.SplitHostPort(addr)
					if splitErr == nil {
						remoteIP = host
					}
				}
			},
			WroteRequest: func(_ httptrace.WroteRequestInfo) {
				wroteReq = time.Now()
			},
			GotFirstResponseByte: func() {
				if !wroteReq.IsZero() {
					ttfbMs = msSince(wroteReq)
				}
			},
		}

		req, err := http.NewRequestWithContext(httptrace.WithClientTrace(ctx, trace), http.MethodGet, url, nil)
		if err != nil {
			res.Error = err.Error()
			return res
		}
		resp, err := client.Do(req)
		if err != nil {
			res.Error = err.Error()
			return res
		}
		_, _ = io.Copy(io.Discard, resp.Body)
		resp.Body.Close()

		if i == 0 {
			res.TCPMs = round1(tcpMs)
			if remoteIP != "" {
				res.IP = remoteIP
			}
		} else if ttfbMs > 0 {
			warmSamples = append(warmSamples, ttfbMs)
		}
	}

	if len(warmSamples) > 0 {
		res.TTFBMs = round1(medianFloat(warmSamples))
	} else {
		res.TTFBMs = res.TCPMs
	}
	return res
}

func probeEdgeIP(ctx context.Context, cand Candidate, baselineMs float64, warmCount int) ProbeResult {
	res := ProbeResult{
		IP:        cand.IP,
		Sources:   cand.Sources,
		IsCurrent: cand.IsCurrent,
		IsPinned:  cand.IsPinned,
	}
	if warmCount < 1 {
		warmCount = 3
	}

	dialer := &net.Dialer{
		Timeout:   5 * time.Second,
		KeepAlive: 15 * time.Second,
	}

	transport := &http.Transport{
		DialContext: func(dialCtx context.Context, network, _ string) (net.Conn, error) {
			return dialer.DialContext(dialCtx, "tcp4", net.JoinHostPort(cand.IP, "443"))
		},
		TLSClientConfig: &tls.Config{
			ServerName: TargetHost,
			MinVersion: tls.VersionTLS12,
		},
		ForceAttemptHTTP2:   true,
		MaxIdleConns:        2,
		IdleConnTimeout:     15 * time.Second,
		TLSHandshakeTimeout: 5 * time.Second,
	}
	defer transport.CloseIdleConnections()

	client := &http.Client{
		Transport: transport,
		Timeout:   10 * time.Second,
		CheckRedirect: func(_ *http.Request, _ []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}

	samples := make([]float64, 0, warmCount)
	nonceBase := time.Now().UnixNano()

	for i := 0; i <= warmCount; i++ {
		var connStart, tlsStart, wroteReq time.Time
		var connMs, tlsMs, ttfbMs float64

		trace := &httptrace.ClientTrace{
			ConnectStart: func(_, _ string) {
				connStart = time.Now()
			},
			ConnectDone: func(_, _ string, err error) {
				if err == nil && !connStart.IsZero() {
					connMs = msSince(connStart)
				}
			},
			TLSHandshakeStart: func() {
				tlsStart = time.Now()
			},
			TLSHandshakeDone: func(_ tls.ConnectionState, err error) {
				if err == nil && !tlsStart.IsZero() {
					tlsMs = msSince(tlsStart)
				}
			},
			WroteRequest: func(_ httptrace.WroteRequestInfo) {
				wroteReq = time.Now()
			},
			GotFirstResponseByte: func() {
				if !wroteReq.IsZero() {
					ttfbMs = msSince(wroteReq)
				}
			},
		}

		reqURL := fmt.Sprintf("https://%s%s%d", TargetHost, ProbePathPrefix, nonceBase+int64(i))
		req, err := http.NewRequestWithContext(httptrace.WithClientTrace(ctx, trace), http.MethodGet, reqURL, nil)
		if err != nil {
			res.Error = err.Error()
			return res
		}
		req.Header.Set("User-Agent", "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36")
		req.Header.Set("Accept", "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8")
		req.Header.Set("Cache-Control", "no-cache")

		resp, err := client.Do(req)
		if err != nil {
			res.Error = simplifyNetErr(err)
			return res
		}
		_, _ = io.Copy(io.Discard, resp.Body)
		resp.Body.Close()

		if i == 0 {
			res.EdgePingMs = round1(connMs)
			res.TLSMs = round1(tlsMs)
			res.StatusCode = resp.StatusCode
			res.AkamaiGRN = resp.Header.Get("Akamai-Grn")
			serverHdr := strings.ToLower(resp.Header.Get("Server"))
			cacheHdr := strings.ToLower(resp.Header.Get("Cache-Control"))
			res.OriginVerified = strings.Contains(serverHdr, "nginx") &&
				(strings.Contains(cacheHdr, "no-store") || strings.Contains(cacheHdr, "no-cache"))
		} else if ttfbMs > 0 {
			samples = append(samples, round1(ttfbMs))
		}
	}

	if len(samples) == 0 {
		res.Error = "no warm response samples collected"
		return res
	}

	sorted := append([]float64(nil), samples...)
	sort.Float64s(sorted)

	res.Samples = samples
	res.OriginTTFBMs = round1(medianFloat(sorted))
	res.MinTTFBMs = round1(sorted[0])
	res.MaxTTFBMs = round1(sorted[len(sorted)-1])
	res.JitterMs = round1(res.MaxTTFBMs - res.MinTTFBMs)
	if baselineMs > 0 {
		res.DeltaVsBaselineMs = round1(res.OriginTTFBMs - baselineMs)
	}
	return res
}

func msSince(t time.Time) float64 {
	return float64(time.Since(t).Microseconds()) / 1000.0
}

func round1(v float64) float64 {
	return math.Round(v*10) / 10
}

func medianFloat(sorted []float64) float64 {
	n := len(sorted)
	if n == 0 {
		return 0
	}
	cp := append([]float64(nil), sorted...)
	sort.Float64s(cp)
	if n%2 == 1 {
		return cp[n/2]
	}
	return (cp[n/2-1] + cp[n/2]) / 2.0
}

func simplifyNetErr(err error) string {
	s := err.Error()
	if strings.Contains(s, "context deadline exceeded") || strings.Contains(s, "i/o timeout") {
		return "Timed out"
	}
	if strings.Contains(s, "connection refused") {
		return "Connection refused"
	}
	if strings.Contains(s, "connection reset") {
		return "Connection reset"
	}
	if len(s) > 80 {
		return s[:77] + "..."
	}
	return s
}

func runLiveMonitorLoop(ctx context.Context, appCtx context.Context, ip string) {
	dialer := &net.Dialer{
		Timeout:   5 * time.Second,
		KeepAlive: 30 * time.Second,
	}
	transport := &http.Transport{
		DialContext: func(dialCtx context.Context, _, _ string) (net.Conn, error) {
			return dialer.DialContext(dialCtx, "tcp4", net.JoinHostPort(ip, "443"))
		},
		TLSClientConfig: &tls.Config{
			ServerName: TargetHost,
			MinVersion: tls.VersionTLS12,
		},
		ForceAttemptHTTP2:   true,
		MaxIdleConns:        2,
		IdleConnTimeout:     60 * time.Second,
		TLSHandshakeTimeout: 5 * time.Second,
	}
	defer transport.CloseIdleConnections()

	client := &http.Client{
		Transport: transport,
		Timeout:   8 * time.Second,
		CheckRedirect: func(_ *http.Request, _ []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}

	var lastEdgeMs float64
	probeOnce := func(seq int, warmUp bool) {
		var connStart, wroteReq time.Time
		var connMs, ttfbMs float64

		trace := &httptrace.ClientTrace{
			ConnectStart: func(_, _ string) {
				connStart = time.Now()
			},
			ConnectDone: func(_, _ string, err error) {
				if err == nil && !connStart.IsZero() {
					connMs = msSince(connStart)
				}
			},
			WroteRequest: func(_ httptrace.WroteRequestInfo) {
				wroteReq = time.Now()
			},
			GotFirstResponseByte: func() {
				if !wroteReq.IsZero() {
					ttfbMs = msSince(wroteReq)
				}
			},
		}

		reqURL := fmt.Sprintf("https://%s%s%d", TargetHost, ProbePathPrefix, time.Now().UnixNano())
		req, err := http.NewRequestWithContext(httptrace.WithClientTrace(ctx, trace), http.MethodGet, reqURL, nil)
		if err != nil {
			return
		}
		req.Header.Set("User-Agent", "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36")
		req.Header.Set("Cache-Control", "no-cache")

		resp, err := client.Do(req)
		if ctx.Err() != nil {
			return
		}
		if err != nil {
			if !warmUp && appCtx != nil {
				wailsRuntime.EventsEmit(appCtx, "live:sample", LiveSample{
					IP:        ip,
					Timestamp: time.Now().Format("3:04:05"),
					Seq:       seq,
					Error:     simplifyNetErr(err),
				})
			}
			return
		}
		_, _ = io.Copy(io.Discard, resp.Body)
		resp.Body.Close()

		if connMs > 0 {
			lastEdgeMs = round1(connMs)
		}
		if warmUp {
			return
		}
		if appCtx != nil && ttfbMs > 0 {
			wailsRuntime.EventsEmit(appCtx, "live:sample", LiveSample{
				IP:         ip,
				TTFBMs:     round1(ttfbMs),
				EdgePingMs: lastEdgeMs,
				Timestamp:  time.Now().Format("3:04:05"),
				Seq:        seq,
			})
		}
	}

	// Prime the HTTP/2 connection silently, then take an immediate first warm reading
	probeOnce(0, true)
	if ctx.Err() != nil {
		return
	}
	seq := 1
	probeOnce(seq, false)

	ticker := time.NewTicker(1500 * time.Millisecond)
	defer ticker.Stop()

	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			seq++
			probeOnce(seq, false)
		}
	}
}

func lookupLocations(ctx context.Context, ips []string) map[string]string {
	out := make(map[string]string)
	seen := make(map[string]bool)
	valid := make([]string, 0, len(ips))
	for _, raw := range ips {
		ip := net.ParseIP(strings.TrimSpace(raw))
		if ip == nil || ip.To4() == nil {
			continue
		}
		clean := ip.To4().String()
		if !seen[clean] {
			seen[clean] = true
			valid = append(valid, clean)
		}
	}
	if len(valid) == 0 {
		return out
	}

	reqCtx, cancel := context.WithTimeout(ctx, 4500*time.Millisecond)
	defer cancel()

	url := "https://get.geojs.io/v1/ip/geo.json?ip=" + strings.Join(valid, ",")
	req, err := http.NewRequestWithContext(reqCtx, http.MethodGet, url, nil)
	if err != nil {
		return out
	}
	req.Header.Set("User-Agent", "SkyCurrent/1.0")

	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		return out
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return out
	}

	body, err := io.ReadAll(io.LimitReader(resp.Body, 256*1024))
	if err != nil {
		return out
	}

	type geoEntry struct {
		IP          string `json:"ip"`
		City        string `json:"city"`
		Region      string `json:"region"`
		CountryCode string `json:"country_code"`
		Country     string `json:"country"`
	}

	var entries []geoEntry
	if err := json.Unmarshal(body, &entries); err != nil {
		var single geoEntry
		if err2 := json.Unmarshal(body, &single); err2 == nil && single.IP != "" {
			entries = []geoEntry{single}
		} else {
			return out
		}
	}

	for _, e := range entries {
		if e.IP == "" {
			continue
		}
		city := strings.TrimSpace(e.City)
		region := strings.TrimSpace(e.Region)
		cc := strings.TrimSpace(e.CountryCode)
		country := strings.TrimSpace(e.Country)

		var label string
		switch {
		case city != "" && cc != "":
			label = city + ", " + cc
		case region != "" && cc != "":
			label = region + ", " + cc
		case city != "":
			label = city
		case country != "":
			label = country
		}
		if label != "" {
			out[e.IP] = label
		}
	}
	return out
}
