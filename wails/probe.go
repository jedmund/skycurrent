package main

import (
	"context"
	"crypto/tls"
	"fmt"
	"io"
	"math"
	"net"
	"net/http"
	"net/http/httptrace"
	"sort"
	"strings"
	"time"

	wailsRuntime "github.com/wailsapp/wails/v2/pkg/runtime"
)

const (
	TargetHost      = "game.granbluefantasy.jp"
	AWSBaselineHost = "dynamodb.ap-northeast-1.amazonaws.com"
	ProbePathPrefix = "/r?t="
	// Scans and re-tests take the same number of samples so their results compare fairly.
	SampleCount = 5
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
