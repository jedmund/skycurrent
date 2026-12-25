//go:build windows

package main

import (
	"fmt"
	"os"
	"runtime"
	"strings"
	"sync"
	"syscall"
	"unsafe"

	wailsRuntime "github.com/wailsapp/wails/v2/pkg/runtime"
)

var (
	modUser32   = syscall.NewLazyDLL("user32.dll")
	modShell32  = syscall.NewLazyDLL("shell32.dll")
	modKernel32 = syscall.NewLazyDLL("kernel32.dll")

	procRegisterClassExW      = modUser32.NewProc("RegisterClassExW")
	procCreateWindowExW       = modUser32.NewProc("CreateWindowExW")
	procDestroyWindow         = modUser32.NewProc("DestroyWindow")
	procDefWindowProcW        = modUser32.NewProc("DefWindowProcW")
	procGetMessageW           = modUser32.NewProc("GetMessageW")
	procTranslateMessage      = modUser32.NewProc("TranslateMessage")
	procDispatchMessageW      = modUser32.NewProc("DispatchMessageW")
	procPostMessageW          = modUser32.NewProc("PostMessageW")
	procPostQuitMessage       = modUser32.NewProc("PostQuitMessage")
	procRegisterWindowMessage = modUser32.NewProc("RegisterWindowMessageW")
	procCreatePopupMenu       = modUser32.NewProc("CreatePopupMenu")
	procDestroyMenu           = modUser32.NewProc("DestroyMenu")
	procAppendMenuW           = modUser32.NewProc("AppendMenuW")
	procSetMenuDefaultItem    = modUser32.NewProc("SetMenuDefaultItem")
	procTrackPopupMenu        = modUser32.NewProc("TrackPopupMenu")
	procGetCursorPos          = modUser32.NewProc("GetCursorPos")
	procSetForegroundWindow   = modUser32.NewProc("SetForegroundWindow")
	procLoadIconW             = modUser32.NewProc("LoadIconW")
	procDestroyIcon           = modUser32.NewProc("DestroyIcon")

	procShellNotifyIconW = modShell32.NewProc("Shell_NotifyIconW")
	procExtractIconExW   = modShell32.NewProc("ExtractIconExW")

	procGetModuleHandleW = modKernel32.NewProc("GetModuleHandleW")
)

const (
	wmNull          = 0x0000
	wmDestroy       = 0x0002
	wmCommand       = 0x0111
	wmLButtonUp     = 0x0202
	wmLButtonDblClk = 0x0203
	wmRButtonUp     = 0x0205
	wmContextMenu   = 0x007B
	wmApp           = 0x8000
	wmTrayCallback  = wmApp + 1
	wmTrayUpdateTip = wmApp + 2
	wmTrayShutdown  = wmApp + 3

	nimAdd    = 0x00000000
	nimModify = 0x00000001
	nimDelete = 0x00000002

	nifMessage = 0x00000001
	nifIcon    = 0x00000002
	nifTip     = 0x00000004

	mfString    = 0x00000000
	mfSeparator = 0x00000800
	mfGrayed    = 0x00000001
	mfDisabled  = 0x00000002

	tpmLeftAlign   = 0x0000
	tpmRightButton = 0x0002
	tpmBottomAlign = 0x0020

	idiApplication = 32512

	trayCmdOpen       = 1001
	trayCmdScan       = 1002
	trayCmdUnpin      = 1003
	trayCmdQuit       = 1004
	trayCmdNodeBase   = 2000
	trayMaxMenuNodes  = 12
	trayCmdClearBase  = 3000
	trayMaxMenuClears = 8
)

type wndClassExW struct {
	cbSize        uint32
	style         uint32
	lpfnWndProc   uintptr
	cbClsExtra    int32
	cbWndExtra    int32
	hInstance     uintptr
	hIcon         uintptr
	hCursor       uintptr
	hbrBackground uintptr
	lpszMenuName  *uint16
	lpszClassName *uint16
	hIconSm       uintptr
}

type winPoint struct {
	X int32
	Y int32
}

type winMsg struct {
	HWnd    uintptr
	Message uint32
	WParam  uintptr
	LParam  uintptr
	Time    uint32
	Pt      winPoint
}

type notifyIconDataW struct {
	cbSize           uint32
	hWnd             uintptr
	uID              uint32
	uFlags           uint32
	uCallbackMessage uint32
	hIcon            uintptr
	szTip            [128]uint16
	dwState          uint32
	dwStateMask      uint32
	szInfo           [256]uint16
	uVersion         uint32
	szInfoTitle      [64]uint16
	dwInfoFlags      uint32
	guidItem         [16]byte
	hBalloonIcon     uintptr
}

type windowsTray struct {
	app               *App
	mu                sync.Mutex
	hwnd              uintptr
	hIcon             uintptr
	ownIcon           bool
	taskbarCreatedMsg uint32
	menuNodeIPs       []string
	menuClearIDs      []string
	active            bool
	tooltip           string
}

var (
	globalTrayMu sync.Mutex
	globalTray   *windowsTray
)

func startPlatformTray(app *App) {
	t := &windowsTray{
		app:     app,
		tooltip: "SkyCurrent",
	}

	globalTrayMu.Lock()
	globalTray = t
	globalTrayMu.Unlock()

	go t.runLoop()
}

func stopPlatformTray() {
	globalTrayMu.Lock()
	t := globalTray
	globalTrayMu.Unlock()
	if t == nil {
		return
	}
	t.mu.Lock()
	hwnd := t.hwnd
	t.mu.Unlock()
	if hwnd != 0 {
		procPostMessageW.Call(hwnd, wmTrayShutdown, 0, 0)
	}
}

func isPlatformTrayActive() bool {
	globalTrayMu.Lock()
	t := globalTray
	globalTrayMu.Unlock()
	if t == nil {
		return false
	}
	t.mu.Lock()
	defer t.mu.Unlock()
	return t.active
}

func updatePlatformTrayTooltip(tip string) {
	globalTrayMu.Lock()
	t := globalTray
	globalTrayMu.Unlock()
	if t == nil {
		return
	}
	t.mu.Lock()
	t.tooltip = tip
	hwnd := t.hwnd
	t.mu.Unlock()
	if hwnd != 0 {
		procPostMessageW.Call(hwnd, wmTrayUpdateTip, 0, 0)
	}
}

func loadTrayIcon() (uintptr, bool) {
	if exePath, err := os.Executable(); err == nil && exePath != "" {
		if pathPtr, err := syscall.UTF16PtrFromString(exePath); err == nil {
			var smallIcon uintptr
			n, _, _ := procExtractIconExW.Call(
				uintptr(unsafe.Pointer(pathPtr)),
				0,
				0,
				uintptr(unsafe.Pointer(&smallIcon)),
				1,
			)
			if n > 0 && smallIcon != 0 {
				return smallIcon, true
			}
		}
	}
	hIcon, _, _ := procLoadIconW.Call(0, uintptr(idiApplication))
	return hIcon, false
}

func (t *windowsTray) runLoop() {
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()

	hInstance, _, _ := procGetModuleHandleW.Call(0)
	className, _ := syscall.UTF16PtrFromString("SkyCurrentTrayWindowClass")
	winTitle, _ := syscall.UTF16PtrFromString("SkyCurrentTray")
	taskbarMsgName, _ := syscall.UTF16PtrFromString("TaskbarCreated")

	tbMsg, _, _ := procRegisterWindowMessage.Call(uintptr(unsafe.Pointer(taskbarMsgName)))

	wc := wndClassExW{
		cbSize:        uint32(unsafe.Sizeof(wndClassExW{})),
		lpfnWndProc:   syscall.NewCallback(trayWndProc),
		hInstance:     hInstance,
		lpszClassName: className,
	}
	procRegisterClassExW.Call(uintptr(unsafe.Pointer(&wc)))

	hwnd, _, _ := procCreateWindowExW.Call(
		0,
		uintptr(unsafe.Pointer(className)),
		uintptr(unsafe.Pointer(winTitle)),
		0,
		0, 0, 0, 0,
		0, 0, hInstance, 0,
	)
	if hwnd == 0 {
		return
	}

	hIcon, ownIcon := loadTrayIcon()

	t.mu.Lock()
	t.hwnd = hwnd
	t.hIcon = hIcon
	t.ownIcon = ownIcon
	t.taskbarCreatedMsg = uint32(tbMsg)
	t.mu.Unlock()

	t.addIcon()

	var msg winMsg
	for {
		ret, _, _ := procGetMessageW.Call(uintptr(unsafe.Pointer(&msg)), 0, 0, 0)
		if int32(ret) <= 0 {
			break
		}
		procTranslateMessage.Call(uintptr(unsafe.Pointer(&msg)))
		procDispatchMessageW.Call(uintptr(unsafe.Pointer(&msg)))
	}

	t.removeIcon()
	if ownIcon && hIcon != 0 {
		procDestroyIcon.Call(hIcon)
	}
}

func copyUTF16Tip(dst *[128]uint16, text string) {
	u16, err := syscall.UTF16FromString(text)
	if err != nil {
		return
	}
	limit := len(dst) - 1
	if len(u16) > limit {
		u16 = u16[:limit]
	}
	copy(dst[:], u16)
	dst[len(u16)] = 0
}

func (t *windowsTray) addIcon() {
	t.mu.Lock()
	hwnd := t.hwnd
	hIcon := t.hIcon
	tip := t.tooltip
	t.mu.Unlock()

	if hwnd == 0 {
		return
	}

	var nid notifyIconDataW
	nid.cbSize = uint32(unsafe.Sizeof(nid))
	nid.hWnd = hwnd
	nid.uID = 1
	nid.uFlags = nifMessage | nifIcon | nifTip
	nid.uCallbackMessage = wmTrayCallback
	nid.hIcon = hIcon
	copyUTF16Tip(&nid.szTip, tip)

	ok, _, _ := procShellNotifyIconW.Call(nimAdd, uintptr(unsafe.Pointer(&nid)))
	t.mu.Lock()
	t.active = ok != 0
	t.mu.Unlock()
}

func (t *windowsTray) modifyTooltip() {
	t.mu.Lock()
	hwnd := t.hwnd
	tip := t.tooltip
	active := t.active
	t.mu.Unlock()

	if hwnd == 0 || !active {
		return
	}

	var nid notifyIconDataW
	nid.cbSize = uint32(unsafe.Sizeof(nid))
	nid.hWnd = hwnd
	nid.uID = 1
	nid.uFlags = nifTip
	copyUTF16Tip(&nid.szTip, tip)

	procShellNotifyIconW.Call(nimModify, uintptr(unsafe.Pointer(&nid)))
}

func (t *windowsTray) removeIcon() {
	t.mu.Lock()
	hwnd := t.hwnd
	t.active = false
	t.hwnd = 0
	t.mu.Unlock()

	if hwnd == 0 {
		return
	}

	var nid notifyIconDataW
	nid.cbSize = uint32(unsafe.Sizeof(nid))
	nid.hWnd = hwnd
	nid.uID = 1
	procShellNotifyIconW.Call(nimDelete, uintptr(unsafe.Pointer(&nid)))
}

func appendMenuText(hMenu uintptr, flags uint32, id uintptr, text string) {
	ptr, err := syscall.UTF16PtrFromString(text)
	if err != nil {
		return
	}
	procAppendMenuW.Call(hMenu, uintptr(flags), id, uintptr(unsafe.Pointer(ptr)))
}

func (t *windowsTray) showContextMenu() {
	t.mu.Lock()
	hwnd := t.hwnd
	t.mu.Unlock()
	if hwnd == 0 {
		return
	}

	snap := t.app.getTraySnapshot()

	hMenu, _, _ := procCreatePopupMenu.Call()
	if hMenu == 0 {
		return
	}
	defer procDestroyMenu.Call(hMenu)

	// Header summary
	header := "SkyCurrent"
	if snap.Scanning {
		header = "SkyCurrent — Scanning Akamai nodes..."
	} else if snap.BaselineMs > 0 {
		header = fmt.Sprintf("SkyCurrent — AWS Tokyo %.1f ms", snap.BaselineMs)
	}
	appendMenuText(hMenu, mfString|mfDisabled|mfGrayed, 0, header)
	if snap.RouteAlert != nil {
		appendMenuText(hMenu, mfString|mfDisabled|mfGrayed, 0, "⚠ "+snap.RouteAlert.Message)
	}

	appendMenuText(hMenu, mfString, trayCmdOpen, "Open SkyCurrent")
	procSetMenuDefaultItem.Call(hMenu, trayCmdOpen, 0)

	scanFlags := uint32(mfString)
	if snap.Scanning {
		scanFlags |= mfDisabled | mfGrayed
	}
	appendMenuText(hMenu, scanFlags, trayCmdScan, "Scan Akamai Nodes")

	// Top nodes quick launch
	var nodeIPs []string
	if len(snap.TopNodes) > 0 {
		procAppendMenuW.Call(hMenu, mfSeparator, 0, 0)
		if snap.DefaultBrowserName != "" {
			appendMenuText(hMenu, mfString|mfDisabled|mfGrayed, 0, fmt.Sprintf("Launch %s routed to:", snap.DefaultBrowserName))
		}
		for i, node := range snap.TopNodes {
			if i >= trayMaxMenuNodes {
				break
			}
			nodeIPs = append(nodeIPs, node.IP)
			var tags []string
			if node.IP == snap.PinnedIP {
				tags = append(tags, "Pinned")
			} else if snap.FavoriteIPs[node.IP] {
				tags = append(tags, "★")
			} else if node.IP == snap.BestIP {
				tags = append(tags, "Best")
			} else if node.IsCurrent {
				tags = append(tags, "System")
			}
			locPart := ""
			if node.Location != "" {
				locPart = "  ·  " + node.Location
			}
			var label string
			if node.Error != "" {
				label = fmt.Sprintf("%s%s  (error)", node.IP, locPart)
			} else {
				label = fmt.Sprintf("%s%s  (%.1f ms)", node.IP, locPart, node.OriginTTFBMs)
			}
			if len(tags) > 0 {
				label += "  [" + strings.Join(tags, ", ") + "]"
			}
			appendMenuText(hMenu, mfString, uintptr(trayCmdNodeBase+i), label)
		}
	}

	t.mu.Lock()
	t.menuNodeIPs = nodeIPs
	t.mu.Unlock()

	// Active browser routes & hosts pin
	var clearIDs []string
	if len(snap.ActiveRoutes) > 0 || snap.PinnedIP != "" {
		procAppendMenuW.Call(hMenu, mfSeparator, 0, 0)
		for i, r := range snap.ActiveRoutes {
			if i >= trayMaxMenuClears {
				break
			}
			clearIDs = append(clearIDs, r.Browser.ID)
			appendMenuText(hMenu, mfString, uintptr(trayCmdClearBase+i), fmt.Sprintf("Reset %s Override (%s)", r.Browser.Name, r.IP))
		}
		if snap.PinnedIP != "" {
			appendMenuText(hMenu, mfString, trayCmdUnpin, fmt.Sprintf("Unpin Hosts (%s)", snap.PinnedIP))
		}
	}

	t.mu.Lock()
	t.menuClearIDs = clearIDs
	t.mu.Unlock()

	procAppendMenuW.Call(hMenu, mfSeparator, 0, 0)
	appendMenuText(hMenu, mfString, trayCmdQuit, "Quit SkyCurrent")

	var pt winPoint
	procGetCursorPos.Call(uintptr(unsafe.Pointer(&pt)))
	procSetForegroundWindow.Call(hwnd)
	procTrackPopupMenu.Call(hMenu, tpmLeftAlign|tpmBottomAlign|tpmRightButton, uintptr(pt.X), uintptr(pt.Y), 0, hwnd, 0)
	procPostMessageW.Call(hwnd, wmNull, 0, 0)
}

func (t *windowsTray) handleCommand(cmdID int) {
	switch {
	case cmdID == trayCmdOpen:
		t.showMainWindow()
	case cmdID == trayCmdScan:
		if t.app.ctx != nil {
			wailsRuntime.EventsEmit(t.app.ctx, "menu:scan")
		}
	case cmdID == trayCmdUnpin:
		go func() {
			_, _ = t.app.UnpinIP()
		}()
	case cmdID == trayCmdQuit:
		t.app.QuitApp()
	case cmdID >= trayCmdNodeBase && cmdID < trayCmdNodeBase+trayMaxMenuNodes:
		idx := cmdID - trayCmdNodeBase
		t.mu.Lock()
		var ip string
		if idx >= 0 && idx < len(t.menuNodeIPs) {
			ip = t.menuNodeIPs[idx]
		}
		t.mu.Unlock()
		if ip != "" {
			go func(targetIP string) {
				_, _ = t.app.LaunchBrowser("", targetIP)
			}(ip)
		}
	case cmdID >= trayCmdClearBase && cmdID < trayCmdClearBase+trayMaxMenuClears:
		idx := cmdID - trayCmdClearBase
		t.mu.Lock()
		var browserID string
		if idx >= 0 && idx < len(t.menuClearIDs) {
			browserID = t.menuClearIDs[idx]
		}
		t.mu.Unlock()
		if browserID != "" {
			go func(id string) {
				_, _ = t.app.ClearBrowserOverride(id)
			}(browserID)
		}
	}
}

func (t *windowsTray) showMainWindow() {
	if t.app.ctx == nil {
		return
	}
	wailsRuntime.WindowUnminimise(t.app.ctx)
	wailsRuntime.WindowShow(t.app.ctx)
}

func trayWndProc(hwnd uintptr, msg uint32, wParam, lParam uintptr) uintptr {
	globalTrayMu.Lock()
	t := globalTray
	globalTrayMu.Unlock()

	if t != nil {
		if msg == t.taskbarCreatedMsg && t.taskbarCreatedMsg != 0 {
			t.addIcon()
			return 0
		}

		switch msg {
		case wmTrayCallback:
			switch uint32(lParam & 0xFFFF) {
			case wmLButtonUp, wmLButtonDblClk:
				t.showMainWindow()
			case wmRButtonUp, wmContextMenu:
				t.showContextMenu()
			}
			return 0
		case wmTrayUpdateTip:
			t.modifyTooltip()
			return 0
		case wmTrayShutdown:
			t.removeIcon()
			procDestroyWindow.Call(hwnd)
			return 0
		case wmCommand:
			cmdID := int(wParam & 0xFFFF)
			t.handleCommand(cmdID)
			return 0
		case wmDestroy:
			procPostQuitMessage.Call(0)
			return 0
		}
	}

	ret, _, _ := procDefWindowProcW.Call(hwnd, uintptr(msg), wParam, lParam)
	return ret
}
