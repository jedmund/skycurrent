//go:build !windows && !linux

package main

func startPlatformTray(_ *App) {}

func stopPlatformTray() {}

func isPlatformTrayActive() bool {
	return false
}

func updatePlatformTrayTooltip(_ string) {}
