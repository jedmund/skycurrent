//go:build windows

package main

import (
	"encoding/base64"
	"encoding/json"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"time"
	"unicode/utf16"
	"unsafe"
)

func supportsWindowsMica() bool {
	ntdll := syscall.NewLazyDLL("ntdll.dll")
	proc := ntdll.NewProc("RtlGetNtVersionNumbers")
	var major, minor, build uint32
	_, _, _ = proc.Call(
		uintptr(unsafe.Pointer(&major)),
		uintptr(unsafe.Pointer(&minor)),
		uintptr(unsafe.Pointer(&build)),
	)
	build &= 0xFFFF
	return major > 10 || (major == 10 && build >= 22621)
}

func encodePowerShellUTF16LE(script string) string {
	u16 := utf16.Encode([]rune(script))
	buf := make([]byte, len(u16)*2)
	for i, r := range u16 {
		buf[i*2] = byte(r)
		buf[i*2+1] = byte(r >> 8)
	}
	return base64.StdEncoding.EncodeToString(buf)
}

func hiddenPSCommand(script string) *exec.Cmd {
	cmd := exec.Command("powershell.exe", "-NoProfile", "-WindowStyle", "Hidden", "-Command", script)
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true}
	return cmd
}

func hostsFilePath() string {
	sysRoot := os.Getenv("SystemRoot")
	if sysRoot == "" {
		sysRoot = `C:\Windows`
	}
	return filepath.Join(sysRoot, "System32", "drivers", "etc", "hosts")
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

	errFile, err := os.CreateTemp("", "skycurrent-err-*.txt")
	if err != nil {
		return err
	}
	errPath := errFile.Name()
	errFile.Close()
	defer os.Remove(errPath)

	psEsc := func(s string) string {
		return "'" + strings.ReplaceAll(s, "'", "''") + "'"
	}

	elevatedScript := fmt.Sprintf(`
$ErrorActionPreference = 'Stop'
try {
  $src = %s
  $dst = %s
  if (Test-Path -LiteralPath $dst) {
    $item = Get-Item -LiteralPath $dst -Force
    if ($item.IsReadOnly) { $item.IsReadOnly = $false }
  }
  $text = [System.IO.File]::ReadAllText($src, [System.Text.Encoding]::UTF8)
  $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
  [System.IO.File]::WriteAllText($dst, $text, $utf8NoBom)
  & ipconfig /flushdns | Out-Null
  exit 0
} catch {
  [System.IO.File]::WriteAllText(%s, $_.Exception.Message, [System.Text.Encoding]::UTF8)
  exit 1
}
`, psEsc(tmpPath), psEsc(hostsFilePath()), psEsc(errPath))

	encoded := encodePowerShellUTF16LE(elevatedScript)
	argList := "-NoProfile -NonInteractive -WindowStyle Hidden -EncodedCommand " + encoded
	launcher := fmt.Sprintf(
		"$p = Start-Process -FilePath 'powershell.exe' -ArgumentList '%s' -Verb RunAs -WindowStyle Hidden -PassThru -Wait; exit $p.ExitCode",
		argList,
	)

	out, err := hiddenPSCommand(launcher).CombinedOutput()
	if err != nil {
		if errBytes, readErr := os.ReadFile(errPath); readErr == nil {
			if detail := strings.TrimSpace(string(errBytes)); detail != "" {
				return fmt.Errorf("%s", detail)
			}
		}
		msg := strings.TrimSpace(string(out))
		if strings.Contains(strings.ToLower(msg), "canceled by the user") {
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
	pf := os.Getenv("ProgramFiles")
	pf86 := os.Getenv("ProgramFiles(x86)")
	localApp := os.Getenv("LocalAppData")

	candidates := []struct {
		id    string
		name  string
		paths []string
	}{
		{
			id:   "vivaldi",
			name: "Vivaldi",
			paths: []string{
				filepath.Join(localApp, "Vivaldi", "Application", "vivaldi.exe"),
				filepath.Join(pf, "Vivaldi", "Application", "vivaldi.exe"),
			},
		},
		{
			id:   "chrome",
			name: "Google Chrome",
			paths: []string{
				filepath.Join(pf, "Google", "Chrome", "Application", "chrome.exe"),
				filepath.Join(pf86, "Google", "Chrome", "Application", "chrome.exe"),
				filepath.Join(localApp, "Google", "Chrome", "Application", "chrome.exe"),
			},
		},
		{
			id:   "iron",
			name: "SRWare Iron",
			paths: []string{
				filepath.Join(pf, "SRWare Iron (64-Bit)", "chrome.exe"),
				filepath.Join(pf, "SRWare Iron (64-Bit)", "iron.exe"),
				filepath.Join(pf, "SRWare Iron", "chrome.exe"),
				filepath.Join(pf, "SRWare Iron", "iron.exe"),
				filepath.Join(pf86, "SRWare Iron", "chrome.exe"),
				filepath.Join(pf86, "SRWare Iron", "iron.exe"),
				filepath.Join(localApp, "SRWare Iron", "chrome.exe"),
				filepath.Join(localApp, "SRWare Iron", "iron.exe"),
			},
		},
		{
			id:   "edge",
			name: "Microsoft Edge",
			paths: []string{
				filepath.Join(pf86, "Microsoft", "Edge", "Application", "msedge.exe"),
				filepath.Join(pf, "Microsoft", "Edge", "Application", "msedge.exe"),
				filepath.Join(localApp, "Microsoft", "Edge", "Application", "msedge.exe"),
			},
		},
		{
			id:   "brave",
			name: "Brave",
			paths: []string{
				filepath.Join(pf, "BraveSoftware", "Brave-Browser", "Application", "brave.exe"),
				filepath.Join(pf86, "BraveSoftware", "Brave-Browser", "Application", "brave.exe"),
				filepath.Join(localApp, "BraveSoftware", "Brave-Browser", "Application", "brave.exe"),
			},
		},
		{
			id:   "chromium",
			name: "Chromium",
			paths: []string{
				filepath.Join(localApp, "Chromium", "Application", "chrome.exe"),
				filepath.Join(pf, "Chromium", "Application", "chrome.exe"),
			},
		},
	}

	var found []BrowserInfo
	for _, c := range candidates {
		for _, p := range c.paths {
			if p == "" {
				continue
			}
			if info, err := os.Stat(p); err == nil && !info.IsDir() {
				found = append(found, BrowserInfo{
					ID:          c.id,
					Name:        c.name,
					Path:        p,
					IconDataURL: extractWinExeIcon(p),
				})
				break
			}
		}
	}
	return found
}

func extractWinExeIcon(exePath string) string {
	psEsc := "'" + strings.ReplaceAll(exePath, "'", "''") + "'"
	ps := fmt.Sprintf(`
Add-Type -AssemblyName System.Drawing
$ico = [System.Drawing.Icon]::ExtractAssociatedIcon(%s)
if ($ico) {
  $bmp = $ico.ToBitmap()
  $ms = New-Object System.IO.MemoryStream
  $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
  [Convert]::ToBase64String($ms.ToArray())
  $ms.Dispose(); $bmp.Dispose(); $ico.Dispose()
}
`, psEsc)
	out, err := hiddenPSCommand(ps).Output()
	if err != nil {
		return ""
	}
	b64 := strings.TrimSpace(string(out))
	if b64 == "" {
		return ""
	}
	return "data:image/png;base64," + b64
}

func detectActiveBrowserRoutes(browsers []BrowserInfo) map[string]ActiveBrowserRoute {
	routes := make(map[string]ActiveBrowserRoute)
	if len(browsers) == 0 {
		return routes
	}

	ps := `Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -like '*host-resolver-rules*' } | Select-Object ExecutablePath, CommandLine | ConvertTo-Json -Compress`
	out, err := hiddenPSCommand(ps).Output()
	if err != nil {
		return routes
	}
	raw := strings.TrimSpace(string(out))
	if raw == "" {
		return routes
	}

	type procEntry struct {
		ExecutablePath string `json:"ExecutablePath"`
		CommandLine    string `json:"CommandLine"`
	}
	var entries []procEntry
	if strings.HasPrefix(raw, "[") {
		_ = json.Unmarshal([]byte(raw), &entries)
	} else {
		var single procEntry
		if json.Unmarshal([]byte(raw), &single) == nil {
			entries = []procEntry{single}
		}
	}

	needle := "MAP " + TargetHost + " "
	for _, e := range entries {
		idx := strings.Index(e.CommandLine, needle)
		if idx < 0 {
			continue
		}
		rest := e.CommandLine[idx+len(needle):]
		var ipBuf strings.Builder
		for _, ch := range rest {
			if (ch >= '0' && ch <= '9') || ch == '.' {
				ipBuf.WriteRune(ch)
			} else {
				break
			}
		}
		ip := ipBuf.String()
		if parsed := net.ParseIP(ip); parsed == nil || parsed.To4() == nil {
			continue
		}
		for _, b := range browsers {
			if strings.EqualFold(b.Path, e.ExecutablePath) {
				routes[b.ID] = ActiveBrowserRoute{
					Browser:    b,
					IP:         ip,
					LaunchedAt: time.Now().Format(time.RFC3339),
				}
				break
			}
		}
	}
	return routes
}

func isBrowserRunning(browser BrowserInfo) bool {
	psEsc := "'" + strings.ReplaceAll(browser.Path, "'", "''") + "'"
	cmd := fmt.Sprintf("if (Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.Path -ieq %s }) { 'YES' }", psEsc)
	out, err := hiddenPSCommand(cmd).Output()
	if err == nil {
		return strings.Contains(string(out), "YES")
	}
	exeName := filepath.Base(browser.Path)
	fbCmd := exec.Command("tasklist", "/FI", fmt.Sprintf("IMAGENAME eq %s", exeName), "/NH")
	fbCmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true}
	fallback, err := fbCmd.Output()
	if err != nil {
		return false
	}
	return strings.Contains(strings.ToLower(string(fallback)), strings.ToLower(exeName))
}

func quitBrowserGracefully(browser BrowserInfo) error {
	psEsc := "'" + strings.ReplaceAll(browser.Path, "'", "''") + "'"
	cmd := fmt.Sprintf("Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.Path -ieq %s } | ForEach-Object { $_.CloseMainWindow() | Out-Null }", psEsc)
	_ = hiddenPSCommand(cmd).Run()

	deadline := time.Now().Add(6 * time.Second)
	for time.Now().Before(deadline) {
		if !isBrowserRunning(browser) {
			return nil
		}
		time.Sleep(200 * time.Millisecond)
	}
	return fmt.Errorf("%s did not exit in time; please close it and try again", browser.Name)
}

func launchBrowserWithPoP(browser BrowserInfo, ip string) error {
	cmd := exec.Command(
		browser.Path,
		fmt.Sprintf("--host-resolver-rules=MAP %s %s", TargetHost, ip),
		"https://"+TargetHost,
	)
	return cmd.Start()
}
