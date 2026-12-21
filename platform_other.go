//go:build !darwin && !windows

package main

import "fmt"

func hostsFilePath() string {
	return "/etc/hosts"
}

func writeHostsElevated(_ string) error {
	return fmt.Errorf("hosts pinning is supported on macOS and Windows")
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

func launchBrowserWithPoP(_ BrowserInfo, _ string, _ bool) error {
	return fmt.Errorf("direct browser launch is supported on macOS and Windows")
}

func launchBrowserClean(_ BrowserInfo) error {
	return fmt.Errorf("direct browser launch is supported on macOS and Windows")
}

func detectActiveBrowserRoutes(_ []BrowserInfo) map[string]ActiveBrowserRoute {
	return make(map[string]ActiveBrowserRoute)
}

func supportsWindowsMica() bool {
	return false
}

func getWindowsAccentColor() string {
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
