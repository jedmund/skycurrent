package main

import (
	"encoding/json"
	"os"
	"path/filepath"
)

type appSettings struct {
	DefaultBrowserID string `json:"defaultBrowserId"`
}

func settingsFilePath() string {
	cfgDir, err := os.UserConfigDir()
	if err != nil || cfgDir == "" {
		cfgDir = os.TempDir()
	}
	return filepath.Join(cfgDir, "SkyCurrent", "settings.json")
}

func loadSettings() appSettings {
	var s appSettings
	data, err := os.ReadFile(settingsFilePath())
	if err != nil {
		return s
	}
	_ = json.Unmarshal(data, &s)
	return s
}

func saveSettings(s appSettings) error {
	p := settingsFilePath()
	if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
		return err
	}
	data, err := json.MarshalIndent(s, "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(p, data, 0o644)
}
