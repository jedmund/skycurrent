package main

import (
	"embed"
	"os"
	"runtime"

	"github.com/wailsapp/wails/v2"
	"github.com/wailsapp/wails/v2/pkg/menu"
	"github.com/wailsapp/wails/v2/pkg/menu/keys"
	"github.com/wailsapp/wails/v2/pkg/options"
	"github.com/wailsapp/wails/v2/pkg/options/assetserver"
	"github.com/wailsapp/wails/v2/pkg/options/linux"
	"github.com/wailsapp/wails/v2/pkg/options/mac"
	"github.com/wailsapp/wails/v2/pkg/options/windows"
	wailsRuntime "github.com/wailsapp/wails/v2/pkg/runtime"
)

//go:embed all:frontend/dist
var assets embed.FS

//go:embed build/appicon.png
var appIcon []byte

func buildAppMenu(app *App) *menu.Menu {
	if runtime.GOOS != "darwin" {
		return nil
	}

	m := menu.NewMenu()
	m.Append(menu.AppMenu())
	m.Append(menu.EditMenu())

	actions := m.AddSubmenu("Actions")
	actions.AddText("Scan Akamai Nodes", keys.CmdOrCtrl("r"), func(_ *menu.CallbackData) {
		if app.ctx != nil {
			wailsRuntime.EventsEmit(app.ctx, "menu:scan")
		}
	})
	actions.AddSeparator()
	actions.AddText("Remove Hosts Pin", nil, func(_ *menu.CallbackData) {
		if app.ctx != nil {
			wailsRuntime.EventsEmit(app.ctx, "menu:unpin")
		}
	})

	return m
}

func main() {
	if maybeRunElevatedHelper() {
		return
	}

	startHidden := false
	for _, arg := range os.Args[1:] {
		if arg == "--minimized" {
			startHidden = true
			break
		}
	}

	app := NewApp()
	winMica := supportsWindowsMica()
	bg := &options.RGBA{R: 243, G: 243, B: 243, A: 255}
	if winMica {
		bg = &options.RGBA{R: 0, G: 0, B: 0, A: 0}
	}

	err := wails.Run(&options.App{
		Title:       "SkyCurrent",
		Width:       1040,
		Height:      640,
		MinWidth:    820,
		MinHeight:   520,
		StartHidden: startHidden,
		Menu:        buildAppMenu(app),
		AssetServer: &assetserver.Options{
			Assets: assets,
		},
		BackgroundColour: bg,
		OnStartup:        app.startup,
		OnBeforeClose:    app.beforeClose,
		OnShutdown:       app.shutdown,
		Bind: []interface{}{
			app,
		},
		Mac: &mac.Options{
			TitleBar: &mac.TitleBar{
				TitlebarAppearsTransparent: true,
				HideTitle:                  true,
				HideTitleBar:               false,
				FullSizeContent:            true,
				UseToolbar:                 true,
				HideToolbarSeparator:       true,
			},
			Appearance:           mac.DefaultAppearance,
			WebviewIsTransparent: false,
			WindowIsTranslucent:  false,
			About: &mac.AboutInfo{
				Title:   "SkyCurrent",
				Message: "Granblue Fantasy Akamai edge node finder & latency tester.",
				Icon:    appIcon,
			},
		},
		Windows: &windows.Options{
			WebviewIsTransparent: winMica,
			WindowIsTranslucent:  winMica,
			BackdropType:         windows.Mica,
			Theme:                windows.SystemDefault,
		},
		Linux: &linux.Options{
			Icon:                appIcon,
			WindowIsTranslucent: false,
			WebviewGpuPolicy:    linux.WebviewGpuPolicyOnDemand,
			ProgramName:         "skycurrent",
		},
	})

	if err != nil {
		println("Error:", err.Error())
	}
}
