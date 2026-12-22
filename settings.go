package main

import (
	"encoding/json"
	"os"
	"path/filepath"
)

type AppSettings struct {
	DefaultBrowserID   string   `json:"defaultBrowserId"`
	CustomIPs          []string `json:"customIps,omitempty"`
	FavoriteIPs        []string `json:"favoriteIps,omitempty"`
	AutoRefreshSeconds int      `json:"autoRefreshSeconds,omitempty"`
	HideFlagBanner     bool     `json:"hideFlagBanner,omitempty"`
	PinnedAt           string   `json:"pinnedAt,omitempty"`
}

func settingsFilePath() (string, error) {
	dir, err := os.UserConfigDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(dir, "SkyCurrent", "settings.json"), nil
}

func loadSettings() AppSettings {
	p, err := settingsFilePath()
	if err != nil {
		return AppSettings{}
	}
	data, err := os.ReadFile(p)
	if err != nil {
		return AppSettings{}
	}
	var s AppSettings
	if err := json.Unmarshal(data, &s); err != nil {
		return AppSettings{}
	}
	return s
}

func saveSettings(s AppSettings) error {
	p, err := settingsFilePath()
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
		return err
	}
	data, err := json.MarshalIndent(s, "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(p, data, 0o644)
}
