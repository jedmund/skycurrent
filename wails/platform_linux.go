//go:build linux

package main

import (
	"bufio"
	"bytes"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"
)

func hostsFilePath() string {
	return "/etc/hosts"
}

func supportsWindowsMica() bool {
	return false
}

func maybeRunElevatedHelper() bool {
	return false
}

// detectDesktopEnvironment returns "gnome", "kde", or "linux" based on XDG environment variables.
func detectDesktopEnvironment() string {
	combined := strings.ToLower(strings.Join([]string{
		os.Getenv("XDG_CURRENT_DESKTOP"),
		os.Getenv("XDG_SESSION_DESKTOP"),
		os.Getenv("DESKTOP_SESSION"),
	}, ":"))

	if strings.Contains(combined, "kde") || strings.Contains(combined, "plasma") {
		return "kde"
	}
	for _, token := range []string{"gnome", "ubuntu", "pop", "budgie", "cinnamon", "pantheon", "zorin"} {
		if strings.Contains(combined, token) {
			return "gnome"
		}
	}
	return "linux"
}

// getSystemAccentColor reads the native accent color on GNOME 47+ (gsettings) or KDE Plasma (kdeglobals).
func getSystemAccentColor() string {
	switch detectDesktopEnvironment() {
	case "kde":
		if c := readKDEAccentColor(); c != "" {
			return c
		}
	case "gnome":
		if c := readGNOMEAccentColor(); c != "" {
			return c
		}
	}
	return ""
}

func readGNOMEAccentColor() string {
	if _, err := exec.LookPath("gsettings"); err != nil {
		return ""
	}
	out, err := exec.Command("gsettings", "get", "org.gnome.desktop.interface", "accent-color").Output()
	if err != nil {
		return ""
	}
	name := strings.Trim(strings.TrimSpace(string(out)), "'\"")
	palette := map[string]string{
		"blue":   "#3584E4",
		"teal":   "#2190A4",
		"green":  "#3A944A",
		"yellow": "#C88800",
		"orange": "#ED5B00",
		"red":    "#E62D42",
		"pink":   "#D56199",
		"purple": "#9141AC",
		"slate":  "#6F8396",
	}
	return palette[strings.ToLower(name)]
}

func readKDEAccentColor() string {
	cfgDir := os.Getenv("XDG_CONFIG_HOME")
	if cfgDir == "" {
		home, err := os.UserHomeDir()
		if err != nil {
			return ""
		}
		cfgDir = filepath.Join(home, ".config")
	}
	f, err := os.Open(filepath.Join(cfgDir, "kdeglobals"))
	if err != nil {
		return ""
	}
	defer f.Close()

	var section string
	var accentRGB, selectionRGB string
	scanner := bufio.NewScanner(f)
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line == "" || strings.HasPrefix(line, "#") || strings.HasPrefix(line, ";") {
			continue
		}
		if strings.HasPrefix(line, "[") && strings.HasSuffix(line, "]") {
			section = line[1 : len(line)-1]
			continue
		}
		k, v, ok := strings.Cut(line, "=")
		if !ok {
			continue
		}
		k = strings.TrimSpace(k)
		v = strings.TrimSpace(v)
		if section == "General" && k == "AccentColor" && v != "" {
			accentRGB = v
		} else if section == "Colors:Selection" && k == "BackgroundNormal" && v != "" {
			selectionRGB = v
		}
	}

	raw := accentRGB
	if raw == "" {
		raw = selectionRGB
	}
	parts := strings.Split(raw, ",")
	if len(parts) < 3 {
		return ""
	}
	r, err1 := strconv.Atoi(strings.TrimSpace(parts[0]))
	g, err2 := strconv.Atoi(strings.TrimSpace(parts[1]))
	b, err3 := strconv.Atoi(strings.TrimSpace(parts[2]))
	if err1 != nil || err2 != nil || err3 != nil {
		return ""
	}
	if r < 0 || r > 255 || g < 0 || g > 255 || b < 0 || b > 255 {
		return ""
	}
	return fmt.Sprintf("#%02X%02X%02X", r, g, b)
}

func autostartDesktopPath() (string, error) {
	cfgDir := os.Getenv("XDG_CONFIG_HOME")
	if cfgDir == "" {
		home, err := os.UserHomeDir()
		if err != nil {
			return "", err
		}
		cfgDir = filepath.Join(home, ".config")
	}
	return filepath.Join(cfgDir, "autostart", "skycurrent.desktop"), nil
}

func isLaunchAtLoginEnabled() bool {
	p, err := autostartDesktopPath()
	if err != nil {
		return false
	}
	_, err = os.Stat(p)
	return err == nil
}

func setLaunchAtLogin(enabled bool) error {
	p, err := autostartDesktopPath()
	if err != nil {
		return err
	}
	if !enabled {
		err := os.Remove(p)
		if os.IsNotExist(err) {
			return nil
		}
		return err
	}

	exePath, err := os.Executable()
	if err != nil {
		return err
	}
	if resolved, err := filepath.EvalSymlinks(exePath); err == nil && resolved != "" {
		exePath = resolved
	}
	if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
		return err
	}

	execLine := fmt.Sprintf(`"%s"`, exePath)
	if isPlatformTrayActive() {
		execLine += " --minimized"
	}

	desktop := fmt.Sprintf(`[Desktop Entry]
Type=Application
Name=SkyCurrent
Comment=Granblue Fantasy Akamai edge node finder
Exec=%s
Icon=skycurrent
Terminal=false
Categories=Network;Utility;
StartupWMClass=skycurrent
X-GNOME-Autostart-enabled=true
`, execLine)
	return os.WriteFile(p, []byte(desktop), 0o644)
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

	if _, err := exec.LookPath("pkexec"); err != nil {
		return fmt.Errorf("pkexec (PolicyKit) is required to edit /etc/hosts")
	}

	quotedTmp := "'" + strings.ReplaceAll(tmpPath, "'", "'\\''") + "'"
	script := fmt.Sprintf(
		`cp %s /etc/hosts && chmod 644 /etc/hosts && `+
			`(command -v resolvectl >/dev/null 2>&1 && resolvectl flush-caches || true) && `+
			`(command -v systemd-resolve >/dev/null 2>&1 && systemd-resolve --flush-caches || true) && `+
			`(command -v nscd >/dev/null 2>&1 && nscd -i hosts || true)`,
		quotedTmp,
	)

	cmd := exec.Command("pkexec", "/bin/sh", "-c", script)
	out, err := cmd.CombinedOutput()
	if err != nil {
		if exitErr, ok := err.(*exec.ExitError); ok {
			// Polkit returns 126 when dismissed by user, 127 when authentication fails
			if exitErr.ExitCode() == 126 {
				return fmt.Errorf("administrator prompt canceled")
			}
		}
		msg := strings.TrimSpace(string(out))
		if strings.Contains(strings.ToLower(msg), "dismissed") || strings.Contains(strings.ToLower(msg), "canceled") {
			return fmt.Errorf("administrator prompt canceled")
		}
		if msg != "" {
			return fmt.Errorf("%s", msg)
		}
		return err
	}
	return nil
}

type linuxBrowserSpec struct {
	id         string
	name       string
	bins       []string
	flatpakID  string
	matchHints []string
}

var linuxBrowserSpecs = []linuxBrowserSpec{
	{
		id:         "vivaldi",
		name:       "Vivaldi",
		bins:       []string{"vivaldi", "vivaldi-stable", "/opt/vivaldi/vivaldi"},
		flatpakID:  "com.vivaldi.Vivaldi",
		matchHints: []string{"vivaldi-bin", "/vivaldi/vivaldi", "com.vivaldi.vivaldi"},
	},
	{
		id:         "chrome",
		name:       "Google Chrome",
		bins:       []string{"google-chrome-stable", "google-chrome", "/opt/google/chrome/chrome"},
		flatpakID:  "com.google.Chrome",
		matchHints: []string{"/google/chrome/chrome", "google-chrome", "com.google.chrome"},
	},
	{
		id:         "iron",
		name:       "SRWare Iron",
		bins:       []string{"iron", "/usr/share/iron/chrome", "/usr/share/iron/iron", "/opt/iron/chrome", "/opt/iron/iron"},
		matchHints: []string{"/iron/chrome", "/iron/iron"},
	},
	{
		id:         "edge",
		name:       "Microsoft Edge",
		bins:       []string{"microsoft-edge-stable", "microsoft-edge", "/opt/microsoft/msedge/msedge"},
		flatpakID:  "com.microsoft.Edge",
		matchHints: []string{"/msedge/msedge", "microsoft-edge", "com.microsoft.edge"},
	},
	{
		id:         "brave",
		name:       "Brave",
		bins:       []string{"brave-browser-stable", "brave-browser", "brave", "/opt/brave.com/brave/brave"},
		flatpakID:  "com.brave.Browser",
		matchHints: []string{"/brave.com/brave/brave", "brave-browser", "com.brave.browser"},
	},
	{
		id:         "chromium",
		name:       "Chromium",
		bins:       []string{"chromium", "chromium-browser", "/snap/bin/chromium"},
		flatpakID:  "org.chromium.Chromium",
		matchHints: []string{"/chromium/chromium", "/chromium/chrome", "chromium-browser", "org.chromium.chromium"},
	},
}

func isFlatpakInstalled(appID string) bool {
	if appID == "" {
		return false
	}
	if _, err := exec.LookPath("flatpak"); err != nil {
		return false
	}
	return exec.Command("flatpak", "info", appID).Run() == nil
}

func detectBrowsers() []BrowserInfo {
	var found []BrowserInfo
	for _, spec := range linuxBrowserSpecs {
		var resolved string
		for _, bin := range spec.bins {
			if strings.HasPrefix(bin, "/") {
				if info, err := os.Stat(bin); err == nil && !info.IsDir() {
					resolved = bin
					break
				}
			} else if p, err := exec.LookPath(bin); err == nil && p != "" {
				resolved = p
				break
			}
		}
		if resolved == "" && isFlatpakInstalled(spec.flatpakID) {
			resolved = "flatpak:" + spec.flatpakID
		}
		if resolved != "" {
			found = append(found, BrowserInfo{
				ID:   spec.id,
				Name: spec.name,
				Path: resolved,
			})
		}
	}
	return found
}

func specForBrowserID(id string) *linuxBrowserSpec {
	for i := range linuxBrowserSpecs {
		if linuxBrowserSpecs[i].id == id {
			return &linuxBrowserSpecs[i]
		}
	}
	return nil
}

func readProcArgs(pid int) []string {
	raw, err := os.ReadFile(fmt.Sprintf("/proc/%d/cmdline", pid))
	if err != nil || len(raw) == 0 {
		return nil
	}
	parts := bytes.Split(raw, []byte{0})
	args := make([]string, 0, len(parts))
	for _, p := range parts {
		if len(p) > 0 {
			args = append(args, string(p))
		}
	}
	return args
}

func procMatchesBrowser(pid int, browser BrowserInfo) bool {
	exe, _ := os.Readlink(fmt.Sprintf("/proc/%d/exe", pid))
	exeLower := strings.ToLower(exe)
	args := readProcArgs(pid)
	if len(args) == 0 && exe == "" {
		return false
	}
	cmdJoined := strings.ToLower(strings.Join(args, " "))

	if strings.HasPrefix(browser.Path, "flatpak:") {
		appID := strings.ToLower(strings.TrimPrefix(browser.Path, "flatpak:"))
		if strings.Contains(cmdJoined, appID) {
			return true
		}
		// Inside Flatpak sandbox, check /.flatpak-info via /proc/<pid>/root if readable
		if info, err := os.ReadFile(fmt.Sprintf("/proc/%d/root/.flatpak-info", pid)); err == nil {
			if strings.Contains(strings.ToLower(string(info)), "name="+appID) {
				return true
			}
		}
		return false
	}

	resolvedBrowser, _ := filepath.EvalSymlinks(browser.Path)
	if resolvedBrowser != "" && exe != "" && strings.EqualFold(exe, resolvedBrowser) {
		return true
	}

	if spec := specForBrowserID(browser.ID); spec != nil {
		for _, hint := range spec.matchHints {
			if strings.Contains(exeLower, hint) || strings.Contains(cmdJoined, hint) {
				return true
			}
		}
	}
	return false
}

func findLinuxBrowserPIDs(browser BrowserInfo) []int {
	entries, err := os.ReadDir("/proc")
	if err != nil {
		return nil
	}
	selfPID := os.Getpid()
	var pids []int
	for _, entry := range entries {
		if !entry.IsDir() {
			continue
		}
		pid, err := strconv.Atoi(entry.Name())
		if err != nil || pid <= 1 || pid == selfPID {
			continue
		}
		if procMatchesBrowser(pid, browser) {
			pids = append(pids, pid)
		}
	}
	return pids
}

func detectActiveBrowserRoutes(browsers []BrowserInfo) map[string]ActiveBrowserRoute {
	routes := make(map[string]ActiveBrowserRoute)
	if len(browsers) == 0 {
		return routes
	}

	entries, err := os.ReadDir("/proc")
	if err != nil {
		return routes
	}
	needle := "MAP " + TargetHost + " "
	selfPID := os.Getpid()

	for _, entry := range entries {
		if !entry.IsDir() {
			continue
		}
		pid, err := strconv.Atoi(entry.Name())
		if err != nil || pid <= 1 || pid == selfPID {
			continue
		}
		args := readProcArgs(pid)
		if len(args) == 0 {
			continue
		}
		cmdline := strings.Join(args, " ")
		idx := strings.Index(cmdline, needle)
		if idx < 0 {
			continue
		}
		rest := cmdline[idx+len(needle):]
		var ipBuf strings.Builder
		for _, ch := range rest {
			if (ch >= '0' && ch <= '9') || ch == '.' {
				ipBuf.WriteRune(ch)
			} else {
				break
			}
		}
		ip := ipBuf.String()
		parsed := net.ParseIP(ip)
		if parsed == nil || parsed.To4() == nil {
			continue
		}
		cleanIP := parsed.To4().String()

		for _, b := range browsers {
			if procMatchesBrowser(pid, b) {
				routes[b.ID] = ActiveBrowserRoute{
					Browser:    b,
					IP:         cleanIP,
					LaunchedAt: time.Now().Format(time.RFC3339),
				}
				break
			}
		}
	}
	return routes
}

func isBrowserRunning(browser BrowserInfo) bool {
	return len(findLinuxBrowserPIDs(browser)) > 0
}

func quitBrowserGracefully(browser BrowserInfo) error {
	if strings.HasPrefix(browser.Path, "flatpak:") {
		appID := strings.TrimPrefix(browser.Path, "flatpak:")
		_ = exec.Command("flatpak", "kill", appID).Run()
	} else {
		for _, pid := range findLinuxBrowserPIDs(browser) {
			_ = syscall.Kill(pid, syscall.SIGTERM)
		}
	}

	deadline := time.Now().Add(6 * time.Second)
	for time.Now().Before(deadline) {
		if !isBrowserRunning(browser) {
			time.Sleep(250 * time.Millisecond)
			return nil
		}
		time.Sleep(200 * time.Millisecond)
	}
	return fmt.Errorf("%s did not exit in time; please close it and try again", browser.Name)
}

func launchBrowserWithNode(browser BrowserInfo, ip string, hideFlagBanner bool) error {
	flagArgs := []string{
		fmt.Sprintf("--host-resolver-rules=MAP %s %s", TargetHost, ip),
	}
	if hideFlagBanner {
		flagArgs = append(flagArgs, "--test-type")
	}
	flagArgs = append(flagArgs, "https://"+TargetHost)

	var cmd *exec.Cmd
	if strings.HasPrefix(browser.Path, "flatpak:") {
		appID := strings.TrimPrefix(browser.Path, "flatpak:")
		args := append([]string{"run", appID}, flagArgs...)
		cmd = exec.Command("flatpak", args...)
	} else {
		cmd = exec.Command(browser.Path, flagArgs...)
	}
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	return cmd.Start()
}

func launchBrowserClean(browser BrowserInfo) error {
	var cmd *exec.Cmd
	if strings.HasPrefix(browser.Path, "flatpak:") {
		appID := strings.TrimPrefix(browser.Path, "flatpak:")
		cmd = exec.Command("flatpak", "run", appID)
	} else {
		cmd = exec.Command(browser.Path)
	}
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	return cmd.Start()
}
