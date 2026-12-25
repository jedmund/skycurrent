//go:build linux

package main

import (
	"bytes"
	"fmt"
	"image"
	_ "image/png"
	"os"
	"strings"
	"sync"

	"github.com/godbus/dbus/v5"
	"github.com/godbus/dbus/v5/introspect"
	"github.com/godbus/dbus/v5/prop"
	wailsRuntime "github.com/wailsapp/wails/v2/pkg/runtime"
)

const (
	sniPath           = dbus.ObjectPath("/StatusNotifierItem")
	sniInterface      = "org.kde.StatusNotifierItem"
	sniWatcherBus     = "org.kde.StatusNotifierWatcher"
	sniWatcherPath    = dbus.ObjectPath("/StatusNotifierWatcher")
	sniWatcherIface   = "org.kde.StatusNotifierWatcher"
	dbusMenuPath      = dbus.ObjectPath("/MenuBar")
	dbusMenuIface     = "com.canonical.dbusmenu"
	linuxTrayMaxNodes = 12
	linuxTrayMaxClr   = 8

	linuxCmdOpen      int32 = 1001
	linuxCmdScan      int32 = 1002
	linuxCmdUnpin     int32 = 1003
	linuxCmdQuit      int32 = 1004
	linuxCmdNodeBase  int32 = 2000
	linuxCmdClearBase int32 = 3000
)

type sniPixmap struct {
	Width  int32
	Height int32
	Data   []byte
}

type sniToolTip struct {
	IconName    string
	IconPixmap  []sniPixmap
	Title       string
	Description string
}

type dbusMenuItem struct {
	ID         int32
	Properties map[string]dbus.Variant
	Children   []dbus.Variant
}

type linuxTray struct {
	app          *App
	mu           sync.Mutex
	conn         *dbus.Conn
	sniProps     *prop.Properties
	menuProps    *prop.Properties
	menuRevision uint32
	menuNodeIPs  []string
	menuClearIDs []string
	active       bool
	tooltip      string
	stopCh       chan struct{}
	iconPixmaps  []sniPixmap
}

var (
	globalLinuxTrayMu sync.Mutex
	globalLinuxTray   *linuxTray
)

func startPlatformTray(app *App) {
	conn, err := dbus.ConnectSessionBus()
	if err != nil {
		return
	}

	t := &linuxTray{
		app:         app,
		conn:        conn,
		tooltip:     "SkyCurrent",
		stopCh:      make(chan struct{}),
		iconPixmaps: decodeAppIconToSNIPixmaps(appIcon),
	}

	if err := t.exportDBusObjects(); err != nil {
		_ = conn.Close()
		return
	}

	globalLinuxTrayMu.Lock()
	globalLinuxTray = t
	globalLinuxTrayMu.Unlock()

	t.registerWithWatcher()
	go t.watchStatusNotifierWatcher()
}

func stopPlatformTray() {
	globalLinuxTrayMu.Lock()
	t := globalLinuxTray
	globalLinuxTray = nil
	globalLinuxTrayMu.Unlock()
	if t == nil {
		return
	}
	close(t.stopCh)
	t.mu.Lock()
	t.active = false
	conn := t.conn
	t.mu.Unlock()
	if conn != nil {
		_ = conn.Close()
	}
}

func isPlatformTrayActive() bool {
	globalLinuxTrayMu.Lock()
	t := globalLinuxTray
	globalLinuxTrayMu.Unlock()
	if t == nil {
		return false
	}
	t.mu.Lock()
	defer t.mu.Unlock()
	return t.active
}

func updatePlatformTrayTooltip(tip string) {
	globalLinuxTrayMu.Lock()
	t := globalLinuxTray
	globalLinuxTrayMu.Unlock()
	if t == nil {
		return
	}
	t.mu.Lock()
	t.tooltip = tip
	props := t.sniProps
	conn := t.conn
	active := t.active
	t.mu.Unlock()

	if !active || conn == nil || props == nil {
		return
	}
	tt := sniToolTip{
		Title:       "SkyCurrent",
		Description: strings.TrimPrefix(tip, "SkyCurrent — "),
	}
	if tt.Description == "SkyCurrent" {
		tt.Description = ""
	}
	props.SetMust(sniInterface, "ToolTip", tt)
	_ = conn.Emit(sniPath, sniInterface+".NewToolTip")
	t.bumpMenuLayout()
}

func decodeAppIconToSNIPixmaps(pngBytes []byte) []sniPixmap {
	src, _, err := image.Decode(bytes.NewReader(pngBytes))
	if err != nil {
		return nil
	}
	bounds := src.Bounds()
	srcW, srcH := bounds.Dx(), bounds.Dy()
	if srcW <= 0 || srcH <= 0 {
		return nil
	}

	// Render 24x24 and 48x48 ARGB32 big-endian pixmaps (box-sampled) for sharp KDE & GNOME tray icons
	var pixmaps []sniPixmap
	for _, dstSize := range []int{24, 48} {
		buf := make([]byte, dstSize*dstSize*4)
		for y := 0; y < dstSize; y++ {
			sy0 := bounds.Min.Y + (y*srcH)/dstSize
			sy1 := bounds.Min.Y + ((y+1)*srcH)/dstSize
			if sy1 <= sy0 {
				sy1 = sy0 + 1
			}
			for x := 0; x < dstSize; x++ {
				sx0 := bounds.Min.X + (x*srcW)/dstSize
				sx1 := bounds.Min.X + ((x+1)*srcW)/dstSize
				if sx1 <= sx0 {
					sx1 = sx0 + 1
				}
				var sumA, sumR, sumG, sumB, count uint64
				for sy := sy0; sy < sy1 && sy < bounds.Max.Y; sy++ {
					for sx := sx0; sx < sx1 && sx < bounds.Max.X; sx++ {
						r, g, b, a := src.At(sx, sy).RGBA()
						sumR += uint64(r >> 8)
						sumG += uint64(g >> 8)
						sumB += uint64(b >> 8)
						sumA += uint64(a >> 8)
						count++
					}
				}
				if count == 0 {
					count = 1
				}
				off := (y*dstSize + x) * 4
				buf[off+0] = byte(sumA / count) // A (network byte order ARGB32)
				buf[off+1] = byte(sumR / count) // R
				buf[off+2] = byte(sumG / count) // G
				buf[off+3] = byte(sumB / count) // B
			}
		}
		pixmaps = append(pixmaps, sniPixmap{
			Width:  int32(dstSize),
			Height: int32(dstSize),
			Data:   buf,
		})
	}
	return pixmaps
}

func (t *linuxTray) exportDBusObjects() error {
	sniObj := &sniHandler{tray: t}
	menuObj := &dbusMenuHandler{tray: t}

	if err := t.conn.Export(sniObj, sniPath, sniInterface); err != nil {
		return err
	}
	if err := t.conn.Export(menuObj, dbusMenuPath, dbusMenuIface); err != nil {
		return err
	}

	sniSpec := prop.Map{
		sniInterface: {
			"Category":   {Value: "ApplicationStatus", Writable: false, Emit: prop.EmitFalse},
			"Id":         {Value: "skycurrent", Writable: false, Emit: prop.EmitFalse},
			"Title":      {Value: "SkyCurrent", Writable: false, Emit: prop.EmitTrue},
			"Status":     {Value: "Active", Writable: false, Emit: prop.EmitTrue},
			"WindowId":   {Value: int32(0), Writable: false, Emit: prop.EmitFalse},
			"ItemIsMenu": {Value: false, Writable: false, Emit: prop.EmitFalse},
			"Menu":       {Value: dbusMenuPath, Writable: false, Emit: prop.EmitFalse},
			"IconName":   {Value: "", Writable: false, Emit: prop.EmitFalse},
			"IconPixmap": {Value: t.iconPixmaps, Writable: false, Emit: prop.EmitTrue},
			"ToolTip": {
				Value:    sniToolTip{Title: "SkyCurrent"},
				Writable: false,
				Emit:     prop.EmitTrue,
			},
		},
	}
	sniProps, err := prop.Export(t.conn, sniPath, sniSpec)
	if err != nil {
		return err
	}
	t.sniProps = sniProps

	menuSpec := prop.Map{
		dbusMenuIface: {
			"Version":       {Value: uint32(3), Writable: false, Emit: prop.EmitFalse},
			"TextDirection": {Value: "ltr", Writable: false, Emit: prop.EmitFalse},
			"Status":        {Value: "normal", Writable: false, Emit: prop.EmitFalse},
			"IconThemePath": {Value: []string{}, Writable: false, Emit: prop.EmitFalse},
		},
	}
	menuProps, err := prop.Export(t.conn, dbusMenuPath, menuSpec)
	if err != nil {
		return err
	}
	t.menuProps = menuProps

	sniIntro := &introspect.Node{
		Name: string(sniPath),
		Interfaces: []introspect.Interface{
			introspect.IntrospectData,
			prop.IntrospectData,
			{
				Name:       sniInterface,
				Methods:    introspect.Methods(sniObj),
				Properties: sniProps.Introspection(sniInterface),
			},
		},
	}
	_ = t.conn.Export(introspect.NewIntrospectable(sniIntro), sniPath, "org.freedesktop.DBus.Introspectable")

	menuIntro := &introspect.Node{
		Name: string(dbusMenuPath),
		Interfaces: []introspect.Interface{
			introspect.IntrospectData,
			prop.IntrospectData,
			{
				Name:       dbusMenuIface,
				Methods:    introspect.Methods(menuObj),
				Properties: menuProps.Introspection(dbusMenuIface),
			},
		},
	}
	_ = t.conn.Export(introspect.NewIntrospectable(menuIntro), dbusMenuPath, "org.freedesktop.DBus.Introspectable")

	// Request a well-known SNI bus name as recommended by the freedesktop/KDE spec
	name := fmt.Sprintf("org.kde.StatusNotifierItem-%d-1", os.Getpid())
	_, _ = t.conn.RequestName(name, dbus.NameFlagDoNotQueue)
	return nil
}

func (t *linuxTray) registerWithWatcher() {
	var hasOwner bool
	err := t.conn.BusObject().Call("org.freedesktop.DBus.NameHasOwner", 0, sniWatcherBus).Store(&hasOwner)
	if err != nil || !hasOwner {
		t.mu.Lock()
		t.active = false
		t.mu.Unlock()
		return
	}

	watcher := t.conn.Object(sniWatcherBus, sniWatcherPath)
	call := watcher.Call(sniWatcherIface+".RegisterStatusNotifierItem", 0, string(sniPath))
	t.mu.Lock()
	t.active = (call.Err == nil)
	t.mu.Unlock()
}

func (t *linuxTray) watchStatusNotifierWatcher() {
	_ = t.conn.AddMatchSignal(
		dbus.WithMatchInterface("org.freedesktop.DBus"),
		dbus.WithMatchMember("NameOwnerChanged"),
		dbus.WithMatchArg(0, sniWatcherBus),
	)
	sigCh := make(chan *dbus.Signal, 8)
	t.conn.Signal(sigCh)
	defer t.conn.RemoveSignal(sigCh)

	for {
		select {
		case <-t.stopCh:
			return
		case sig, ok := <-sigCh:
			if !ok || sig == nil || len(sig.Body) < 3 {
				continue
			}
			newOwner, _ := sig.Body[2].(string)
			if newOwner != "" {
				t.registerWithWatcher()
			} else {
				t.mu.Lock()
				t.active = false
				t.mu.Unlock()
			}
		}
	}
}

func (t *linuxTray) bumpMenuLayout() {
	t.mu.Lock()
	t.menuRevision++
	rev := t.menuRevision
	conn := t.conn
	active := t.active
	t.mu.Unlock()

	if active && conn != nil {
		_ = conn.Emit(dbusMenuPath, dbusMenuIface+".LayoutUpdated", rev, int32(0))
	}
}

func (t *linuxTray) showMainWindow() {
	if t.app.ctx == nil {
		return
	}
	wailsRuntime.WindowUnminimise(t.app.ctx)
	wailsRuntime.WindowShow(t.app.ctx)
}

func (t *linuxTray) buildMenuRoot() (uint32, dbusMenuItem) {
	snap := t.app.getTraySnapshot()

	var children []dbus.Variant
	var nextInfoID int32 = 10

	addLabel := func(id int32, label string, enabled bool) {
		children = append(children, dbus.MakeVariant(dbusMenuItem{
			ID: id,
			Properties: map[string]dbus.Variant{
				"label":   dbus.MakeVariant(label),
				"enabled": dbus.MakeVariant(enabled),
				"visible": dbus.MakeVariant(true),
			},
		}))
	}
	addSep := func() {
		nextInfoID++
		children = append(children, dbus.MakeVariant(dbusMenuItem{
			ID: nextInfoID,
			Properties: map[string]dbus.Variant{
				"type":    dbus.MakeVariant("separator"),
				"visible": dbus.MakeVariant(true),
			},
		}))
	}

	header := "SkyCurrent"
	if snap.Scanning {
		header = "SkyCurrent — Scanning Akamai nodes..."
	} else if snap.BaselineMs > 0 {
		header = fmt.Sprintf("SkyCurrent — AWS Tokyo %.1f ms", snap.BaselineMs)
	}
	nextInfoID++
	addLabel(nextInfoID, header, false)

	if snap.RouteAlert != nil {
		nextInfoID++
		addLabel(nextInfoID, "⚠ "+snap.RouteAlert.Message, false)
	}

	addLabel(linuxCmdOpen, "Open SkyCurrent", true)
	addLabel(linuxCmdScan, "Scan Akamai Nodes", !snap.Scanning)

	var nodeIPs []string
	if len(snap.TopNodes) > 0 {
		addSep()
		if snap.DefaultBrowserName != "" {
			nextInfoID++
			addLabel(nextInfoID, fmt.Sprintf("Launch %s routed to:", snap.DefaultBrowserName), false)
		}
		for i, node := range snap.TopNodes {
			if i >= linuxTrayMaxNodes {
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
				locPart = " · " + node.Location
			}
			var label string
			if node.Error != "" {
				label = fmt.Sprintf("%s%s (error)", node.IP, locPart)
			} else {
				label = fmt.Sprintf("%s%s (%.1f ms)", node.IP, locPart, node.OriginTTFBMs)
			}
			if len(tags) > 0 {
				label += " [" + strings.Join(tags, ", ") + "]"
			}
			addLabel(linuxCmdNodeBase+int32(i), label, true)
		}
	}

	var clearIDs []string
	if len(snap.ActiveRoutes) > 0 || snap.PinnedIP != "" {
		addSep()
		for i, r := range snap.ActiveRoutes {
			if i >= linuxTrayMaxClr {
				break
			}
			clearIDs = append(clearIDs, r.Browser.ID)
			addLabel(linuxCmdClearBase+int32(i), fmt.Sprintf("Reset %s Override (%s)", r.Browser.Name, r.IP), true)
		}
		if snap.PinnedIP != "" {
			addLabel(linuxCmdUnpin, fmt.Sprintf("Unpin /etc/hosts (%s)", snap.PinnedIP), true)
		}
	}

	addSep()
	addLabel(linuxCmdQuit, "Quit SkyCurrent", true)

	t.mu.Lock()
	t.menuNodeIPs = nodeIPs
	t.menuClearIDs = clearIDs
	t.menuRevision++
	rev := t.menuRevision
	t.mu.Unlock()

	root := dbusMenuItem{
		ID: 0,
		Properties: map[string]dbus.Variant{
			"children-display": dbus.MakeVariant("submenu"),
		},
		Children: children,
	}
	return rev, root
}

func (t *linuxTray) handleMenuClick(id int32) {
	switch {
	case id == linuxCmdOpen:
		t.showMainWindow()
	case id == linuxCmdScan:
		if t.app.ctx != nil {
			wailsRuntime.EventsEmit(t.app.ctx, "menu:scan")
		}
	case id == linuxCmdUnpin:
		go func() {
			_, _ = t.app.UnpinIP()
		}()
	case id == linuxCmdQuit:
		t.app.QuitApp()
	case id >= linuxCmdNodeBase && id < linuxCmdNodeBase+linuxTrayMaxNodes:
		idx := int(id - linuxCmdNodeBase)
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
	case id >= linuxCmdClearBase && id < linuxCmdClearBase+linuxTrayMaxClr:
		idx := int(id - linuxCmdClearBase)
		t.mu.Lock()
		var browserID string
		if idx >= 0 && idx < len(t.menuClearIDs) {
			browserID = t.menuClearIDs[idx]
		}
		t.mu.Unlock()
		if browserID != "" {
			go func(bid string) {
				_, _ = t.app.ClearBrowserOverride(bid)
			}(browserID)
		}
	}
}

// MARK: - D-Bus Exported Handlers

type sniHandler struct {
	tray *linuxTray
}

func (h *sniHandler) Activate(_, _ int32) *dbus.Error {
	h.tray.showMainWindow()
	return nil
}

func (h *sniHandler) SecondaryActivate(_, _ int32) *dbus.Error {
	h.tray.showMainWindow()
	return nil
}

func (h *sniHandler) ContextMenu(_, _ int32) *dbus.Error {
	return nil
}

func (h *sniHandler) Scroll(_ int32, _ string) *dbus.Error {
	return nil
}

type dbusMenuHandler struct {
	tray *linuxTray
}

func (h *dbusMenuHandler) GetLayout(parentID int32, _ int32, _ []string) (uint32, dbusMenuItem, *dbus.Error) {
	if parentID != 0 {
		h.tray.mu.Lock()
		rev := h.tray.menuRevision
		h.tray.mu.Unlock()
		return rev, dbusMenuItem{ID: parentID}, nil
	}
	rev, root := h.tray.buildMenuRoot()
	return rev, root, nil
}

func (h *dbusMenuHandler) GetGroupProperties(_ []int32, _ []string) ([]struct {
	ID         int32
	Properties map[string]dbus.Variant
}, *dbus.Error) {
	return nil, nil
}

func (h *dbusMenuHandler) GetProperty(_ int32, _ string) (dbus.Variant, *dbus.Error) {
	return dbus.MakeVariant(""), nil
}

func (h *dbusMenuHandler) Event(id int32, eventID string, _ dbus.Variant, _ uint32) *dbus.Error {
	if eventID == "clicked" {
		h.tray.handleMenuClick(id)
	}
	return nil
}

func (h *dbusMenuHandler) EventGroup(events []struct {
	ID        int32
	EventID   string
	Data      dbus.Variant
	Timestamp uint32
}) ([]int32, *dbus.Error) {
	for _, ev := range events {
		if ev.EventID == "clicked" {
			h.tray.handleMenuClick(ev.ID)
		}
	}
	return nil, nil
}

func (h *dbusMenuHandler) AboutToShow(id int32) (bool, *dbus.Error) {
	if id == 0 {
		h.tray.bumpMenuLayout()
		return true, nil
	}
	return false, nil
}

func (h *dbusMenuHandler) AboutToShowGroup(ids []int32) ([]int32, []int32, *dbus.Error) {
	for _, id := range ids {
		if id == 0 {
			h.tray.bumpMenuLayout()
			return []int32{0}, nil, nil
		}
	}
	return nil, nil, nil
}
