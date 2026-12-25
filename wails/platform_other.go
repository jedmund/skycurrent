//go:build !darwin && !windows && !linux

package main

import "fmt"

func hostsFilePath() string {
	return "/etc/hosts"
}

func writeHostsElevated(_ string) error {
	return fmt.Errorf("hosts pinning is supported on macOS, Windows, and Linux")
}

func detectBrowsers() []BrowserInfo {
	return nil
}

func isBrowserRunning(_ BrowserInfo) bool {
	return false
}

func quitBrowserGracefully(_ BrowserInfo) error {
	return nil
}

func launchBrowserWithNode(_ BrowserInfo, _ string, _ bool) error {
	return fmt.Errorf("direct browser launch is supported on macOS, Windows, and Linux")
}

func launchBrowserClean(_ BrowserInfo) error {
	return fmt.Errorf("direct browser launch is supported on macOS, Windows, and Linux")
}

func detectActiveBrowserRoutes(_ []BrowserInfo) map[string]ActiveBrowserRoute {
	return make(map[string]ActiveBrowserRoute)
}

func supportsWindowsMica() bool {
	return false
}

func detectDesktopEnvironment() string {
	return ""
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
