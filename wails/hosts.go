package main

import (
	"fmt"
	"net"
	"os"
	"strings"
)

const (
	hostsMarkerStart = "# SkyCurrent start"
	hostsMarkerEnd   = "# SkyCurrent end"
)

type BrowserInfo struct {
	ID          string `json:"id"`
	Name        string `json:"name"`
	Path        string `json:"path"`
	IconDataURL string `json:"iconDataUrl,omitempty"`
}

type ActiveBrowserRoute struct {
	Browser    BrowserInfo `json:"browser"`
	IP         string      `json:"ip"`
	LaunchedAt string      `json:"launchedAt"`
}

func readPinnedIP() string {
	data, err := os.ReadFile(hostsFilePath())
	if err != nil {
		return ""
	}
	lines := strings.Split(strings.ReplaceAll(string(data), "\r\n", "\n"), "\n")
	inBlock := false
	for _, raw := range lines {
		line := strings.TrimSpace(raw)
		if line == hostsMarkerStart {
			inBlock = true
			continue
		}
		if line == hostsMarkerEnd {
			inBlock = false
			continue
		}
		if inBlock && line != "" && !strings.HasPrefix(line, "#") {
			fields := strings.Fields(line)
			if len(fields) >= 2 && fields[1] == TargetHost {
				if ip := net.ParseIP(fields[0]); ip != nil && ip.To4() != nil {
					return ip.To4().String()
				}
			}
		}
	}
	return ""
}

func buildUpdatedHostsContent(existing string, newIP string) string {
	eol := "\n"
	if strings.Contains(existing, "\r\n") {
		eol = "\r\n"
	}

	normalized := strings.ReplaceAll(existing, "\r\n", "\n")
	lines := strings.Split(normalized, "\n")

	kept := make([]string, 0, len(lines)+4)
	inBlock := false
	for _, line := range lines {
		trimmed := strings.TrimSpace(line)
		if trimmed == hostsMarkerStart {
			inBlock = true
			continue
		}
		if trimmed == hostsMarkerEnd {
			inBlock = false
			continue
		}
		if !inBlock {
			kept = append(kept, line)
		}
	}

	// Trim trailing blank lines cleanly before re-appending
	for len(kept) > 0 && strings.TrimSpace(kept[len(kept)-1]) == "" {
		kept = kept[:len(kept)-1]
	}

	if newIP != "" {
		if len(kept) > 0 {
			kept = append(kept, "")
		}
		kept = append(kept,
			hostsMarkerStart,
			fmt.Sprintf("%s %s", newIP, TargetHost),
			hostsMarkerEnd,
		)
	}

	return strings.Join(kept, eol) + eol
}

func setPinnedIP(ip string) error {
	cleanIP := strings.TrimSpace(ip)
	if cleanIP != "" {
		parsed := net.ParseIP(cleanIP)
		if parsed == nil || parsed.To4() == nil {
			return fmt.Errorf("invalid IPv4 address: %q", ip)
		}
		cleanIP = parsed.To4().String()
	}

	existingBytes, err := os.ReadFile(hostsFilePath())
	if err != nil {
		return fmt.Errorf("failed to read hosts file: %w", err)
	}

	updated := buildUpdatedHostsContent(string(existingBytes), cleanIP)
	return writeHostsElevated(updated)
}
