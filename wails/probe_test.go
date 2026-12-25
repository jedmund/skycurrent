package main

import (
	"context"
	"strings"
	"testing"
	"time"
)

func TestBuildUpdatedHostsContentUnix(t *testing.T) {
	initial := "127.0.0.1 localhost\n::1 localhost\n"

	pinned := buildUpdatedHostsContent(initial, "23.214.22.232")
	if !strings.Contains(pinned, "# SkyCurrent start\n23.214.22.232 game.granbluefantasy.jp\n# SkyCurrent end\n") {
		t.Fatalf("unexpected pinned hosts content:\n%s", pinned)
	}

	replaced := buildUpdatedHostsContent(pinned, "23.216.149.201")
	if strings.Contains(replaced, "23.214.22.232") || !strings.Contains(replaced, "23.216.149.201 game.granbluefantasy.jp") {
		t.Fatalf("failed to replace pinned IP:\n%s", replaced)
	}

	removed := buildUpdatedHostsContent(replaced, "")
	if strings.Contains(removed, "SkyCurrent") || strings.Contains(removed, "game.granbluefantasy.jp") {
		t.Fatalf("failed to remove SkyCurrent block:\n%s", removed)
	}
	if removed != initial {
		t.Fatalf("expected clean restoration to %q, got %q", initial, removed)
	}
}

func TestBuildUpdatedHostsContentWindowsCRLF(t *testing.T) {
	initial := "# Windows hosts\r\n127.0.0.1 localhost\r\n"

	pinned := buildUpdatedHostsContent(initial, "23.214.22.232")
	if !strings.Contains(pinned, "# SkyCurrent start\r\n23.214.22.232 game.granbluefantasy.jp\r\n# SkyCurrent end\r\n") {
		t.Fatalf("expected CRLF preservation, got:\n%q", pinned)
	}

	removed := buildUpdatedHostsContent(pinned, "")
	if removed != initial {
		t.Fatalf("expected %q, got %q", initial, removed)
	}
}

func TestLiveDiscoveryAndBaseline(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()

	baseline := probeAWSBaseline(ctx)
	if baseline.Error != "" {
		t.Fatalf("baseline error: %s", baseline.Error)
	}
	if baseline.TTFBMs <= 0 {
		t.Fatalf("expected positive baseline TTFB, got %+v", baseline)
	}

	cands, currentIPs := discoverCandidates(ctx, "", nil, nil, nil)
	if len(cands) == 0 {
		t.Fatalf("expected at least one discovered Akamai edge candidate")
	}
	t.Logf("AWS Tokyo baseline: %.1f ms (TCP %.1f ms), discovered %d unique nodes (current: %v)",
		baseline.TTFBMs, baseline.TCPMs, len(cands), currentIPs)

	res := probeEdgeIP(ctx, cands[0], baseline.TTFBMs, 2)
	if res.Error != "" {
		t.Fatalf("probeEdgeIP(%s) error: %s", cands[0].IP, res.Error)
	}
	if !res.OriginVerified {
		t.Fatalf("expected originVerified=true for %s (status=%d grn=%q)", res.IP, res.StatusCode, res.AkamaiGRN)
	}
	t.Logf("Sample probe %s: edge=%.1f ms, originTTFB=%.1f ms, delta=%+.1f ms, grn=%s",
		res.IP, res.EdgePingMs, res.OriginTTFBMs, res.DeltaVsBaselineMs, res.AkamaiGRN)
}
