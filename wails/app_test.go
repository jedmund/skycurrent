package main

import (
	"context"
	"errors"
	"reflect"
	"strings"
	"testing"
)

func TestSortProbeResults(t *testing.T) {
	results := []ProbeResult{
		{IP: "23.1.1.3", OriginTTFBMs: 0, Error: "Timed out"},
		{IP: "23.1.1.2", OriginTTFBMs: 145.0, EdgePingMs: 12.0},
		{IP: "23.1.1.1", OriginTTFBMs: 120.5, EdgePingMs: 8.0},
		{IP: "23.1.1.4", OriginTTFBMs: 120.5, EdgePingMs: 4.0},
	}

	sortProbeResults(results)

	got := []string{results[0].IP, results[1].IP, results[2].IP, results[3].IP}
	want := []string{"23.1.1.4", "23.1.1.1", "23.1.1.2", "23.1.1.3"}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("sortProbeResults order = %v, want %v", got, want)
	}
}

func TestMergeResultKeepsGoodResult(t *testing.T) {
	results := []ProbeResult{{IP: "23.1.1.1", OriginTTFBMs: 115}}
	results = mergeResult(results, ProbeResult{IP: "23.1.1.1", Error: "Timed out"})
	if results[0].OriginTTFBMs != 115 || results[0].Error != "" {
		t.Fatalf("failed re-test replaced a good result: %+v", results[0])
	}

	results = mergeResult(results, ProbeResult{IP: "23.1.1.1", OriginTTFBMs: 121})
	results = mergeResult(results, ProbeResult{IP: "23.1.1.2", Error: "Timed out"})
	results = mergeResult(results, ProbeResult{IP: "23.1.1.2", OriginTTFBMs: 130})
	if len(results) != 2 || results[0].OriginTTFBMs != 121 || results[1].OriginTTFBMs != 130 {
		t.Fatalf("unexpected results after merging: %+v", results)
	}
}

func TestKeepCandidate(t *testing.T) {
	found := []Candidate{{IP: "23.1.1.1", Sources: []string{"Quad9"}}}
	keep := &Candidate{IP: "23.1.1.2", Sources: []string{"Level3"}}

	if got := keepCandidate(found, nil, ""); len(got) != 1 {
		t.Fatalf("nothing selected: got %v", got)
	}
	if got := keepCandidate(found, &found[0], ""); len(got) != 1 {
		t.Fatalf("already found: got %v", got)
	}
	got := keepCandidate(found, keep, "23.1.1.2")
	if len(got) != 2 || got[1].IP != "23.1.1.2" || !got[1].IsPinned || got[1].Sources[0] != "Level3" {
		t.Fatalf("selected node not kept: got %v", got)
	}
}

func TestSlowerWarningNeedsConfirmation(t *testing.T) {
	previous := &ProbeResult{IP: "23.1.1.1", OriginTTFBMs: 115}
	for _, tc := range []struct {
		name  string
		times []float64
		warns bool
	}{
		{"normal, tested once", []float64{120}, false},
		{"one slow moment", []float64{160, 122}, false},
		{"still slow", []float64{160, 158}, true},
	} {
		calls := 0
		res := confirmedTest(context.Background(), previous, 0, func() ProbeResult {
			calls++
			return ProbeResult{IP: "23.1.1.1", OriginTTFBMs: tc.times[calls-1]}
		})
		if calls != len(tc.times) || isSlower(res, previous) != tc.warns {
			t.Fatalf("%s: %d tests, result %.0f ms, warns %v", tc.name, calls, res.OriginTTFBMs, isSlower(res, previous))
		}
	}
}

func TestSelectTrayTopNodesPreservesPinnedFavoritesAndActive(t *testing.T) {
	results := []ProbeResult{
		{IP: "23.10.1.1", OriginTTFBMs: 115},
		{IP: "23.10.1.2", OriginTTFBMs: 118}, // same /24 as .1, favorited
		{IP: "23.10.2.1", OriginTTFBMs: 120},
		{IP: "23.10.3.1", OriginTTFBMs: 122},
		{IP: "23.10.4.1", OriginTTFBMs: 124},
		{IP: "23.10.5.1", OriginTTFBMs: 126},
		{IP: "23.10.6.1", OriginTTFBMs: 128},
		{IP: "23.10.7.1", OriginTTFBMs: 190},  // beyond top 6, active browser
		{IP: "23.10.8.1", Error: "Timed out"}, // failed, pinned
	}

	bestIP, top := selectTrayTopNodes(
		results,
		"23.10.8.1",
		map[string]bool{"23.10.1.2": true},
		map[string]bool{"23.10.7.1": true},
	)

	if bestIP != "23.10.1.1" {
		t.Fatalf("bestIP = %q, want 23.10.1.1", bestIP)
	}

	gotSet := make(map[string]bool, len(top))
	for _, r := range top {
		gotSet[r.IP] = true
	}
	for _, mustKeep := range []string{"23.10.1.1", "23.10.1.2", "23.10.7.1", "23.10.8.1"} {
		if !gotSet[mustKeep] {
			t.Fatalf("expected %s to be included in tray nodes, got %v", mustKeep, top)
		}
	}
}

func TestEvaluateRouteHealth(t *testing.T) {
	results := []ProbeResult{
		{IP: "23.1.1.1", OriginTTFBMs: 118},
		{IP: "23.1.1.2", OriginTTFBMs: 170}, // +52ms slower
		{IP: "23.1.1.3", OriginTTFBMs: 135}, // +17ms (healthy)
		{IP: "23.1.1.4", Error: "Timed out"},
	}

	// Critical when pinned hosts IP is unreachable
	alert := evaluateRouteHealth(results, "23.1.1.4", nil)
	if alert == nil || alert.Severity != "critical" || !alert.IsHostsPin {
		t.Fatalf("expected critical hosts-pin alert, got %+v", alert)
	}

	// Warning when pinned IP is >= 45ms slower than best
	alert = evaluateRouteHealth(results, "23.1.1.2", nil)
	if alert == nil || alert.Severity != "warning" || !alert.IsHostsPin {
		t.Fatalf("expected warning hosts-pin alert, got %+v", alert)
	}

	// Warning when active browser route is >= 45ms slower than best
	alert = evaluateRouteHealth(results, "", []ActiveBrowserRoute{
		{Browser: BrowserInfo{ID: "vivaldi", Name: "Vivaldi"}, IP: "23.1.1.2"},
	})
	if alert == nil || alert.Severity != "warning" || alert.IsHostsPin || !strings.Contains(alert.Message, "Vivaldi") {
		t.Fatalf("expected Vivaldi warning alert, got %+v", alert)
	}

	// Nil when active route is healthy
	alert = evaluateRouteHealth(results, "", []ActiveBrowserRoute{
		{Browser: BrowserInfo{ID: "vivaldi", Name: "Vivaldi"}, IP: "23.1.1.3"},
	})
	if alert != nil {
		t.Fatalf("expected nil alert for healthy route, got %+v", alert)
	}
}

func TestSortSourcesAndDedupe(t *testing.T) {
	sources := []string{"DoH Tokyo", "Quad9", "Custom", "Favorite", "System DNS", "Hosts Pin", "Active Browser"}
	sortSources(sources)
	want := []string{"System DNS", "Hosts Pin", "Active Browser", "Favorite", "Custom", "Quad9", "DoH Tokyo"}
	if !reflect.DeepEqual(sources, want) {
		t.Fatalf("sortSources = %v, want %v", sources, want)
	}

	deduped := dedupeStrings([]string{"1.1.1.1", "8.8.8.8", "1.1.1.1"})
	if !reflect.DeepEqual(deduped, []string{"1.1.1.1", "8.8.8.8"}) {
		t.Fatalf("dedupeStrings = %v", deduped)
	}
}

func TestMedianAndSimplifyNetErr(t *testing.T) {
	if got := medianFloat([]float64{30, 10, 20}); got != 20 {
		t.Fatalf("odd median = %v, want 20", got)
	}
	if got := medianFloat([]float64{40, 10, 30, 20}); got != 25 {
		t.Fatalf("even median = %v, want 25", got)
	}
	if got := simplifyNetErr(errors.New("dial tcp: i/o timeout")); got != "Timed out" {
		t.Fatalf("simplifyNetErr timeout = %q", got)
	}
	if got := simplifyNetErr(errors.New("read: connection reset by peer")); got != "Connection reset" {
		t.Fatalf("simplifyNetErr reset = %q", got)
	}
}
