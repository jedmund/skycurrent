//go:build darwin

package main

import (
	"encoding/base64"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"
)

func hostsFilePath() string {
	return "/etc/hosts"
}

func writeHostsElevated(content string) error {
	tmp, err := os.CreateTemp("", "skycurrent-hosts-*.tmp")
	if err != nil {
		return err
	}
	tmpPath := tmp.Name()
	defer os.Remove(tmpPath)

	if _, err := tmp.WriteString(content); err != nil {
		tmp.Close()
		return err
	}
	if err := tmp.Close(); err != nil {
		return err
	}

	quotedTmp := "'" + strings.ReplaceAll(tmpPath, "'", "'\\''") + "'"
	shellCmd := fmt.Sprintf(
		"cp %s /etc/hosts && chmod 644 /etc/hosts && dscacheutil -flushcache && killall -HUP mDNSResponder",
		quotedTmp,
	)
	appleScript := fmt.Sprintf(
		"do shell script %q with administrator privileges",
		shellCmd,
	)

	out, err := exec.Command("osascript", "-e", appleScript).CombinedOutput()
	if err != nil {
		msg := strings.TrimSpace(string(out))
		if strings.Contains(strings.ToLower(msg), "user canceled") || strings.Contains(msg, "-128") {
			return fmt.Errorf("administrator prompt canceled")
		}
		if msg != "" {
			return fmt.Errorf("%s", msg)
		}
		return err
	}
	return nil
}

func detectBrowsers() []BrowserInfo {
	home, _ := os.UserHomeDir()
	candidates := []struct {
		id     string
		name   string
		bundle string
		exec   string
	}{
		{"vivaldi", "Vivaldi", "Vivaldi.app", "Contents/MacOS/Vivaldi"},
		{"chrome", "Google Chrome", "Google Chrome.app", "Contents/MacOS/Google Chrome"},
		{"iron", "SRWare Iron", "Iron.app", "Contents/MacOS/Iron"},
		{"iron", "SRWare Iron", "SRWare Iron.app", "Contents/MacOS/Iron"},
		{"brave", "Brave", "Brave Browser.app", "Contents/MacOS/Brave Browser"},
		{"edge", "Microsoft Edge", "Microsoft Edge.app", "Contents/MacOS/Microsoft Edge"},
		{"chromium", "Chromium", "Chromium.app", "Contents/MacOS/Chromium"},
	}

	roots := []string{"/Applications"}
	if home != "" {
		roots = append(roots, filepath.Join(home, "Applications"))
	}

	var found []BrowserInfo
	seen := make(map[string]bool)
	for _, c := range candidates {
		for _, root := range roots {
			appBundle := filepath.Join(root, c.bundle)
			binPath := filepath.Join(appBundle, c.exec)
			if info, err := os.Stat(binPath); err == nil && !info.IsDir() && !seen[c.id] {
				seen[c.id] = true
				found = append(found, BrowserInfo{
					ID:          c.id,
					Name:        c.name,
					Path:        binPath,
					IconDataURL: extractMacAppIcon(appBundle),
				})
				break
			}
		}
	}
	return found
}

func extractMacAppIcon(appBundle string) string {
	resourcesDir := filepath.Join(appBundle, "Contents", "Resources")
	var icnsPath string

	// Read CFBundleIconFile from Info.plist
	out, err := exec.Command("defaults", "read", filepath.Join(appBundle, "Contents", "Info"), "CFBundleIconFile").Output()
	if err == nil {
		iconName := strings.TrimSpace(string(out))
		if iconName != "" {
			if !strings.HasSuffix(strings.ToLower(iconName), ".icns") {
				iconName += ".icns"
			}
			candidate := filepath.Join(resourcesDir, iconName)
			if info, statErr := os.Stat(candidate); statErr == nil && !info.IsDir() {
				icnsPath = candidate
			}
		}
	}

	if icnsPath == "" {
		matches, _ := filepath.Glob(filepath.Join(resourcesDir, "*.icns"))
		if len(matches) > 0 {
			icnsPath = matches[0]
		}
	}
	if icnsPath == "" {
		return ""
	}

	tmp, err := os.CreateTemp("", "skycurrent-icon-*.png")
	if err != nil {
		return ""
	}
	tmpPath := tmp.Name()
	tmp.Close()
	defer os.Remove(tmpPath)

	if err := exec.Command("sips", "-s", "format", "png", "-z", "64", "64", icnsPath, "--out", tmpPath).Run(); err != nil {
		return ""
	}

	pngBytes, err := os.ReadFile(tmpPath)
	if err != nil || len(pngBytes) == 0 {
		return ""
	}
	return "data:image/png;base64," + base64.StdEncoding.EncodeToString(pngBytes)
}

func appBundleFromPath(binPath string) string {
	// /Applications/Vivaldi.app/Contents/MacOS/Vivaldi -> /Applications/Vivaldi.app
	return filepath.Dir(filepath.Dir(filepath.Dir(binPath)))
}

func isBrowserRunning(browser BrowserInfo) bool {
	err := exec.Command("pgrep", "-f", browser.Path).Run()
	return err == nil
}

func quitBrowserGracefully(browser BrowserInfo) error {
	appBundle := appBundleFromPath(browser.Path)
	script := fmt.Sprintf("tell application %q to quit", appBundle)
	_ = exec.Command("osascript", "-e", script).Run()

	deadline := time.Now().Add(6 * time.Second)
	for time.Now().Before(deadline) {
		if !isBrowserRunning(browser) {
			return nil
		}
		time.Sleep(150 * time.Millisecond)
	}
	return fmt.Errorf("%s did not exit in time; please close it and try again", browser.Name)
}

func launchBrowserWithNode(browser BrowserInfo, ip string, hideFlagBanner bool) error {
	appBundle := appBundleFromPath(browser.Path)
	args := []string{
		"-a", appBundle,
		"--args",
		fmt.Sprintf("--host-resolver-rules=MAP %s %s", TargetHost, ip),
	}
	if hideFlagBanner {
		args = append(args, "--test-type")
	}
	args = append(args, "https://"+TargetHost)
	cmd := exec.Command("open", args...)
	return cmd.Start()
}

func launchBrowserClean(browser BrowserInfo) error {
	appBundle := appBundleFromPath(browser.Path)
	cmd := exec.Command("open", "-a", appBundle)
	return cmd.Start()
}

func detectActiveBrowserRoutes(_ []BrowserInfo) map[string]ActiveBrowserRoute {
	return make(map[string]ActiveBrowserRoute)
}

func supportsWindowsMica() bool {
	return false
}

func detectDesktopEnvironment() string {
	return "darwin"
}

func getSystemAccentColor() string {
	return ""
}

func isLaunchAtLoginEnabled() bool {
	return false
}

func setLaunchAtLogin(_ bool) error {
	return nil
}

func maybeRunElevatedHelper() bool {
	return false
}
