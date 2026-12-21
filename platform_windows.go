//go:build windows

package main

import (
	"bytes"
	"encoding/base64"
	"fmt"
	"image"
	"image/png"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"time"
	"unicode/utf16"
	"unsafe"

	"golang.org/x/sys/windows/registry"
)

var (
	winModNtdll    = syscall.NewLazyDLL("ntdll.dll")
	winModKernel32 = syscall.NewLazyDLL("kernel32.dll")
	winModUser32   = syscall.NewLazyDLL("user32.dll")
	winModGdi32    = syscall.NewLazyDLL("gdi32.dll")
	winModShell32  = syscall.NewLazyDLL("shell32.dll")
	winModDnsapi   = syscall.NewLazyDLL("dnsapi.dll")

	winProcRtlGetNtVersionNumbers      = winModNtdll.NewProc("RtlGetNtVersionNumbers")
	winProcNtQueryInformationProcess   = winModNtdll.NewProc("NtQueryInformationProcess")
	winProcCreateToolhelp32Snapshot    = winModKernel32.NewProc("CreateToolhelp32Snapshot")
	winProcProcess32FirstW             = winModKernel32.NewProc("Process32FirstW")
	winProcProcess32NextW              = winModKernel32.NewProc("Process32NextW")
	winProcOpenProcess                 = winModKernel32.NewProc("OpenProcess")
	winProcCloseHandle                 = winModKernel32.NewProc("CloseHandle")
	winProcQueryFullProcessImageNameW  = winModKernel32.NewProc("QueryFullProcessImageNameW")
	winProcReadProcessMemory           = winModKernel32.NewProc("ReadProcessMemory")
	winProcWaitForSingleObject         = winModKernel32.NewProc("WaitForSingleObject")
	winProcGetExitCodeProcess          = winModKernel32.NewProc("GetExitCodeProcess")
	winProcGetFileAttributesW          = winModKernel32.NewProc("GetFileAttributesW")
	winProcSetFileAttributesW          = winModKernel32.NewProc("SetFileAttributesW")
	winProcEnumWindows                 = winModUser32.NewProc("EnumWindows")
	winProcGetWindowThreadProcessId    = winModUser32.NewProc("GetWindowThreadProcessId")
	winProcPostMessageW                = winModUser32.NewProc("PostMessageW")
	winProcGetIconInfo                 = winModUser32.NewProc("GetIconInfo")
	winProcDestroyIcon                 = winModUser32.NewProc("DestroyIcon")
	winProcGetDC                       = winModUser32.NewProc("GetDC")
	winProcReleaseDC                   = winModUser32.NewProc("ReleaseDC")
	winProcGetObjectW                  = winModGdi32.NewProc("GetObjectW")
	winProcGetDIBits                   = winModGdi32.NewProc("GetDIBits")
	winProcDeleteObject                = winModGdi32.NewProc("DeleteObject")
	winProcExtractIconExW              = winModShell32.NewProc("ExtractIconExW")
	winProcShellExecuteExW             = winModShell32.NewProc("ShellExecuteExW")
	winProcDnsFlushResolverCache       = winModDnsapi.NewProc("DnsFlushResolverCache")
)

const (
	th32csSnapProcess              = 0x00000002
	processQueryInformation        = 0x0400
	processQueryLimitedInformation = 0x1000
	processVMRead                  = 0x0010
	invalidHandleValue             = ^uintptr(0)
	wmClose                        = 0x0010
	dibRGBColors                   = 0
	biRGB                          = 0
	seeMaskNoCloseProcess          = 0x00000040
	swHide                         = 0
	fileAttributeReadonly          = 0x00000001
	errorCancelled                 = 1223
	runRegistryPath                = `Software\Microsoft\Windows\CurrentVersion\Run`
	runRegistryValueName           = "SkyCurrent"
)

type processEntry32W struct {
	dwSize              uint32
	cntUsage            uint32
	th32ProcessID       uint32
	th32DefaultHeapID   uintptr
	th32ModuleID        uint32
	cntThreads          uint32
	th32ParentProcessID uint32
	pcPriClassBase      int32
	dwFlags             uint32
	szExeFile           [260]uint16
}

type processBasicInformation struct {
	ExitStatus                   uintptr
	PebBaseAddress               uintptr
	AffinityMask                 uintptr
	BasePriority                 uintptr
	UniqueProcessId              uintptr
	InheritedFromUniqueProcessId uintptr
}

type unicodeString struct {
	Length        uint16
	MaximumLength uint16
	_             uint32
	Buffer        uintptr
}

type iconInfo struct {
	fIcon    int32
	xHotspot uint32
	yHotspot uint32
	hbmMask  uintptr
	hbmColor uintptr
}

type gdiBitmap struct {
	bmType       int32
	bmWidth      int32
	bmHeight     int32
	bmWidthBytes int32
	bmPlanes     uint16
	bmBitsPixel  uint16
	bmBits       uintptr
}

type bitmapInfoHeader struct {
	biSize          uint32
	biWidth         int32
	biHeight        int32
	biPlanes        uint16
	biBitCount      uint16
	biCompression   uint32
	biSizeImage     uint32
	biXPelsPerMeter int32
	biYPelsPerMeter int32
	biClrUsed       uint32
	biClrImportant  uint32
}

type shellExecuteInfoW struct {
	cbSize         uint32
	fMask          uint32
	hwnd           uintptr
	lpVerb         *uint16
	lpFile         *uint16
	lpParameters   *uint16
	lpDirectory    *uint16
	nShow          int32
	hInstApp       uintptr
	lpIDList       uintptr
	lpClass        *uint16
	hkeyClass      uintptr
	dwHotKey       uint32
	hIconOrMonitor uintptr
	hProcess       uintptr
}

func supportsWindowsMica() bool {
	var major, minor, build uint32
	_, _, _ = winProcRtlGetNtVersionNumbers.Call(
		uintptr(unsafe.Pointer(&major)),
		uintptr(unsafe.Pointer(&minor)),
		uintptr(unsafe.Pointer(&build)),
	)
	build &= 0xFFFF
	return major > 10 || (major == 10 && build >= 22621)
}

func detectDesktopEnvironment() string {
	return "windows"
}

func getSystemAccentColor() string {
	k, err := registry.OpenKey(registry.CURRENT_USER, `Software\Microsoft\Windows\DWM`, registry.QUERY_VALUE)
	if err != nil {
		return ""
	}
	defer k.Close()

	val, _, err := k.GetIntegerValue("AccentColor")
	if err != nil {
		return ""
	}
	// DWM AccentColor is stored as 0xAABBGGRR
	r := byte(val & 0xFF)
	g := byte((val >> 8) & 0xFF)
	b := byte((val >> 16) & 0xFF)
	return fmt.Sprintf("#%02X%02X%02X", r, g, b)
}

func isLaunchAtLoginEnabled() bool {
	k, err := registry.OpenKey(registry.CURRENT_USER, runRegistryPath, registry.QUERY_VALUE)
	if err != nil {
		return false
	}
	defer k.Close()

	val, _, err := k.GetStringValue(runRegistryValueName)
	return err == nil && strings.TrimSpace(val) != ""
}

func setLaunchAtLogin(enabled bool) error {
	k, _, err := registry.CreateKey(registry.CURRENT_USER, runRegistryPath, registry.SET_VALUE)
	if err != nil {
		return err
	}
	defer k.Close()

	if !enabled {
		err := k.DeleteValue(runRegistryValueName)
		if err == registry.ErrNotExist {
			return nil
		}
		return err
	}

	exePath, err := os.Executable()
	if err != nil {
		return err
	}
	return k.SetStringValue(runRegistryValueName, fmt.Sprintf(`"%s" --minimized`, exePath))
}

func hostsFilePath() string {
	sysRoot := os.Getenv("SystemRoot")
	if sysRoot == "" {
		sysRoot = `C:\Windows`
	}
	return filepath.Join(sysRoot, "System32", "drivers", "etc", "hosts")
}

// maybeRunElevatedHelper runs when SkyCurrent.exe is re-launched via UAC with `--apply-hosts <tmp> <err>`.
// This writes the hosts file and flushes Windows DNS via dnsapi.dll directly — zero PowerShell.
func maybeRunElevatedHelper() bool {
	args := os.Args[1:]
	if len(args) < 3 || args[0] != "--apply-hosts" {
		return false
	}
	srcPath := args[1]
	errPath := args[2]

	writeErr := func(err error) {
		if err != nil && errPath != "" {
			_ = os.WriteFile(errPath, []byte(err.Error()), 0o600)
		}
		os.Exit(1)
	}

	data, err := os.ReadFile(srcPath)
	if err != nil {
		writeErr(fmt.Errorf("could not read temporary hosts file: %w", err))
	}

	dst := hostsFilePath()
	if dstPtr, err := syscall.UTF16PtrFromString(dst); err == nil {
		attrs, _, _ := winProcGetFileAttributesW.Call(uintptr(unsafe.Pointer(dstPtr)))
		if attrs != ^uintptr(0) && (attrs&fileAttributeReadonly) != 0 {
			winProcSetFileAttributesW.Call(uintptr(unsafe.Pointer(dstPtr)), attrs&^uintptr(fileAttributeReadonly))
		}
	}

	if err := os.WriteFile(dst, data, 0o644); err != nil {
		writeErr(err)
	}

	// Flush Windows DNS cache natively via dnsapi.dll
	winProcDnsFlushResolverCache.Call()
	os.Exit(0)
	return true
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

	exePath, err := os.Executable()
	if err != nil {
		return err
	}

	verbPtr, _ := syscall.UTF16PtrFromString("runas")
	filePtr, _ := syscall.UTF16PtrFromString(exePath)
	params := fmt.Sprintf(`--apply-hosts "%s" "%s"`, tmpPath, errPath)
	paramsPtr, _ := syscall.UTF16PtrFromString(params)

	sei := shellExecuteInfoW{
		cbSize:       uint32(unsafe.Sizeof(shellExecuteInfoW{})),
		fMask:        seeMaskNoCloseProcess,
		lpVerb:       verbPtr,
		lpFile:       filePtr,
		lpParameters: paramsPtr,
		nShow:        swHide,
	}

	ok, _, lastErr := winProcShellExecuteExW.Call(uintptr(unsafe.Pointer(&sei)))
	if ok == 0 {
		if errno, isErrno := lastErr.(syscall.Errno); isErrno && errno == errorCancelled {
			return fmt.Errorf("administrator prompt canceled")
		}
		return fmt.Errorf("elevation failed: %v", lastErr)
	}
	if sei.hProcess != 0 {
		defer winProcCloseHandle.Call(sei.hProcess)
		winProcWaitForSingleObject.Call(sei.hProcess, 30000)
		var exitCode uint32
		winProcGetExitCodeProcess.Call(sei.hProcess, uintptr(unsafe.Pointer(&exitCode)))
		if exitCode != 0 {
			if errBytes, readErr := os.ReadFile(errPath); readErr == nil {
				if detail := strings.TrimSpace(string(errBytes)); detail != "" {
					return fmt.Errorf("%s", detail)
				}
			}
			return fmt.Errorf("hosts update failed (exit code %d)", exitCode)
		}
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

// extractWinExeIcon extracts the 32x32 icon from a Windows executable natively via Win32 GDI.
func extractWinExeIcon(exePath string) string {
	pathPtr, err := syscall.UTF16PtrFromString(exePath)
	if err != nil {
		return ""
	}
	var largeIcon, smallIcon uintptr
	n, _, _ := winProcExtractIconExW.Call(
		uintptr(unsafe.Pointer(pathPtr)),
		0,
		uintptr(unsafe.Pointer(&largeIcon)),
		uintptr(unsafe.Pointer(&smallIcon)),
		1,
	)
	if n == 0 {
		return ""
	}
	hIcon := largeIcon
	if hIcon == 0 {
		hIcon = smallIcon
	} else if smallIcon != 0 {
		winProcDestroyIcon.Call(smallIcon)
	}
	if hIcon == 0 {
		return ""
	}
	defer winProcDestroyIcon.Call(hIcon)

	var ii iconInfo
	ok, _, _ := winProcGetIconInfo.Call(hIcon, uintptr(unsafe.Pointer(&ii)))
	if ok == 0 {
		return ""
	}
	if ii.hbmMask != 0 {
		defer winProcDeleteObject.Call(ii.hbmMask)
	}
	if ii.hbmColor == 0 {
		return ""
	}
	defer winProcDeleteObject.Call(ii.hbmColor)

	var bmp gdiBitmap
	res, _, _ := winProcGetObjectW.Call(ii.hbmColor, unsafe.Sizeof(bmp), uintptr(unsafe.Pointer(&bmp)))
	if res == 0 || bmp.bmWidth <= 0 || bmp.bmHeight <= 0 || bmp.bmWidth > 256 || bmp.bmHeight > 256 {
		return ""
	}

	w, h := int(bmp.bmWidth), int(bmp.bmHeight)
	pixels := make([]byte, w*h*4)
	bmi := bitmapInfoHeader{
		biSize:        uint32(unsafe.Sizeof(bitmapInfoHeader{})),
		biWidth:       int32(w),
		biHeight:      -int32(h), // top-down
		biPlanes:      1,
		biBitCount:    32,
		biCompression: biRGB,
	}

	hdc, _, _ := winProcGetDC.Call(0)
	if hdc == 0 {
		return ""
	}
	defer winProcReleaseDC.Call(0, hdc)

	lines, _, _ := winProcGetDIBits.Call(
		hdc,
		ii.hbmColor,
		0,
		uintptr(h),
		uintptr(unsafe.Pointer(&pixels[0])),
		uintptr(unsafe.Pointer(&bmi)),
		dibRGBColors,
	)
	if lines == 0 {
		return ""
	}

	hasAlpha := false
	for i := 3; i < len(pixels); i += 4 {
		if pixels[i] != 0 {
			hasAlpha = true
			break
		}
	}
	if !hasAlpha {
		// Legacy non-alpha icon; fall back cleanly to bundled SVG
		return ""
	}

	img := image.NewNRGBA(image.Rect(0, 0, w, h))
	for i := 0; i < w*h; i++ {
		off := i * 4
		img.Pix[off+0] = pixels[off+2] // R
		img.Pix[off+1] = pixels[off+1] // G
		img.Pix[off+2] = pixels[off+0] // B
		img.Pix[off+3] = pixels[off+3] // A
	}

	var buf bytes.Buffer
	if err := png.Encode(&buf, img); err != nil {
		return ""
	}
	return "data:image/png;base64," + base64.StdEncoding.EncodeToString(buf.Bytes())
}

func queryProcessFullPath(pid uint32) string {
	hProc, _, _ := winProcOpenProcess.Call(processQueryLimitedInformation, 0, uintptr(pid))
	if hProc == 0 {
		return ""
	}
	defer winProcCloseHandle.Call(hProc)

	buf := make([]uint16, 1024)
	size := uint32(len(buf))
	ok, _, _ := winProcQueryFullProcessImageNameW.Call(
		hProc,
		0,
		uintptr(unsafe.Pointer(&buf[0])),
		uintptr(unsafe.Pointer(&size)),
	)
	if ok == 0 || size == 0 {
		return ""
	}
	return syscall.UTF16ToString(buf[:size])
}

func findBrowserPIDs(exePath string) []uint32 {
	targetBase := filepath.Base(exePath)
	snap, _, _ := winProcCreateToolhelp32Snapshot.Call(th32csSnapProcess, 0)
	if snap == 0 || snap == invalidHandleValue {
		return nil
	}
	defer winProcCloseHandle.Call(snap)

	var pe processEntry32W
	pe.dwSize = uint32(unsafe.Sizeof(pe))
	ok, _, _ := winProcProcess32FirstW.Call(snap, uintptr(unsafe.Pointer(&pe)))
	if ok == 0 {
		return nil
	}

	var pids []uint32
	for {
		name := syscall.UTF16ToString(pe.szExeFile[:])
		if strings.EqualFold(name, targetBase) {
			fullPath := queryProcessFullPath(pe.th32ProcessID)
			if fullPath != "" && strings.EqualFold(fullPath, exePath) {
				pids = append(pids, pe.th32ProcessID)
			}
		}
		next, _, _ := winProcProcess32NextW.Call(snap, uintptr(unsafe.Pointer(&pe)))
		if next == 0 {
			break
		}
	}
	return pids
}

func readProcessCommandLine(pid uint32) string {
	hProc, _, _ := winProcOpenProcess.Call(processQueryInformation|processVMRead, 0, uintptr(pid))
	if hProc == 0 {
		return ""
	}
	defer winProcCloseHandle.Call(hProc)

	var pbi processBasicInformation
	var retLen uint32
	status, _, _ := winProcNtQueryInformationProcess.Call(
		hProc,
		0, // ProcessBasicInformation
		uintptr(unsafe.Pointer(&pbi)),
		unsafe.Sizeof(pbi),
		uintptr(unsafe.Pointer(&retLen)),
	)
	if status != 0 || pbi.PebBaseAddress == 0 {
		return ""
	}

	// On Win64 PEB, RTL_USER_PROCESS_PARAMETERS* is at offset 0x20
	var procParams uintptr
	var readBytes uintptr
	ok, _, _ := winProcReadProcessMemory.Call(
		hProc,
		pbi.PebBaseAddress+0x20,
		uintptr(unsafe.Pointer(&procParams)),
		unsafe.Sizeof(procParams),
		uintptr(unsafe.Pointer(&readBytes)),
	)
	if ok == 0 || procParams == 0 {
		return ""
	}

	// On Win64 RTL_USER_PROCESS_PARAMETERS, CommandLine (UNICODE_STRING) is at offset 0x70
	var cmdLine unicodeString
	ok, _, _ = winProcReadProcessMemory.Call(
		hProc,
		procParams+0x70,
		uintptr(unsafe.Pointer(&cmdLine)),
		unsafe.Sizeof(cmdLine),
		uintptr(unsafe.Pointer(&readBytes)),
	)
	if ok == 0 || cmdLine.Length == 0 || cmdLine.Buffer == 0 {
		return ""
	}

	byteLen := int(cmdLine.Length)
	if byteLen > 32768 {
		byteLen = 32768
	}
	raw := make([]uint16, byteLen/2)
	ok, _, _ = winProcReadProcessMemory.Call(
		hProc,
		cmdLine.Buffer,
		uintptr(unsafe.Pointer(&raw[0])),
		uintptr(len(raw)*2),
		uintptr(unsafe.Pointer(&readBytes)),
	)
	if ok == 0 {
		return ""
	}
	return string(utf16.Decode(raw))
}

func detectActiveBrowserRoutes(browsers []BrowserInfo) map[string]ActiveBrowserRoute {
	routes := make(map[string]ActiveBrowserRoute)
	if len(browsers) == 0 {
		return routes
	}

	needle := "MAP " + TargetHost + " "
	for _, b := range browsers {
		for _, pid := range findBrowserPIDs(b.Path) {
			cmdline := readProcessCommandLine(pid)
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
			if parsed := net.ParseIP(ip); parsed != nil && parsed.To4() != nil {
				routes[b.ID] = ActiveBrowserRoute{
					Browser:    b,
					IP:         parsed.To4().String(),
					LaunchedAt: time.Now().Format(time.RFC3339),
				}
				break
			}
		}
	}
	return routes
}

func isBrowserRunning(browser BrowserInfo) bool {
	return len(findBrowserPIDs(browser.Path)) > 0
}

func quitBrowserGracefully(browser BrowserInfo) error {
	pidSet := make(map[uint32]bool)
	for _, pid := range findBrowserPIDs(browser.Path) {
		pidSet[pid] = true
	}
	if len(pidSet) > 0 {
		cb := syscall.NewCallback(func(hwnd, _ uintptr) uintptr {
			var pid uint32
			winProcGetWindowThreadProcessId.Call(hwnd, uintptr(unsafe.Pointer(&pid)))
			if pidSet[pid] {
				winProcPostMessageW.Call(hwnd, wmClose, 0, 0)
			}
			return 1
		})
		winProcEnumWindows.Call(cb, 0)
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

func launchBrowserWithPoP(browser BrowserInfo, ip string, hideFlagBanner bool) error {
	args := []string{
		fmt.Sprintf("--host-resolver-rules=MAP %s %s", TargetHost, ip),
	}
	if hideFlagBanner {
		args = append(args, "--test-type")
	}
	args = append(args, "https://"+TargetHost)

	cmd := exec.Command(browser.Path, args...)
	return cmd.Start()
}

func launchBrowserClean(browser BrowserInfo) error {
	cmd := exec.Command(browser.Path)
	return cmd.Start()
}
