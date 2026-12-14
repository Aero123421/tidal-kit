package main

import (
	"fmt"

	ui "github.com/Aero123421/tidal-kit/bindings/go/v2"
)

func must[T any](value T, err error) T {
	if err != nil {
		panic(err)
	}
	return value
}

func main() {
	mouse := func(action ui.MouseAction, x, y int) ui.Event {
		return ui.Event{Kind: ui.Mouse, Button: ui.MouseLeft, Action: action, X: x, Y: y}
	}
	pixel := func(x int) ui.MousePixels {
		return ui.MousePixels{X: x, Y: 34, CellWidth: 8, CellHeight: 16}
	}
	press := mouse(ui.Press, 5, 2)
	pane := ui.PaneMap{Area: ui.Rect{X: 3, Y: 1, Width: 8, Height: 4}, Width: 128, Height: 32}
	x, y, hit := pane.Pointer(press, pixel(44))
	cx, cy, projected := pane.Project(x, y)
	ex, ey, clamped := pane.Unproject(11, 0, ui.MapClamp)
	_, _, outside := pane.Unproject(11, 2, ui.MapInside)
	if !hit || !projected || !clamped || outside {
		panic("unexpected pane hit")
	}
	fmt.Printf("%g,%g,%g,%g,%d,%d\x00", x, y, cx, cy, int(ex), int(ey))

	screen := must(ui.New(12, 7))
	defer screen.Close()
	h, v := must(ui.NewSlider(100, 25, 15)), must(ui.NewSlider(100, 25))
	steps := []struct {
		active *ui.Slider
		event  ui.Event
		pixels ui.MousePixels
	}{
		{&h, ui.Event{Kind: ui.Key, Code: ui.Right, Mods: ui.Shift}, ui.MousePixels{}},
		{&h, press, pixel(44)},
		{&h, mouse(ui.Move, 5, 2), pixel(47)},
		{&h, ui.Event{Kind: ui.Key, Code: ui.Escape}, ui.MousePixels{}},
		{&v, mouse(ui.Press, 1, 6), ui.MousePixels{}},
		{&v, mouse(ui.Release, 1, 0), ui.MousePixels{}},
	}
	row, column := ui.Rect{X: 3, Y: 2, Width: 11, Height: 1}, ui.Rect{X: 1, Y: 1, Width: 1, Height: 8}
	for _, step := range steps {
		s := step.active
		effect := must(s.Handle(step.event, step.pixels))
		must(h.Draw(screen, row, ui.SplitColumns, s == &h, ui.DefaultTheme()))
		must(v.Draw(screen, column, ui.SplitRows, s == &v, ui.DefaultTheme()))
		drag := 0
		if s.Dragging() {
			drag = 1
		}
		fmt.Printf("%d,%d,%d\x00%s\x00%s\x00", effect, s.Value(), drag, must(screen.Snapshot()), must(screen.Render()))
	}
	fmt.Printf("%s\x00%s\x00%s\x00", must(screen.RenderInline()), must(screen.RenderInline()), must(screen.Render()))
	check := func(err error) {
		if err != nil {
			panic(err)
		}
	}
	check(screen.Clear(0x101820))
	style := ui.Style{FG: 0x90abc0, BG: 0x101820, Attrs: ui.Dim}
	must(screen.Text(8, 2, "NEXT", style))
	parent := must(screen.View(ui.Rect{X: 1, Y: 1, Width: 7, Height: 4}))
	child := must(parent.View(ui.Rect{X: 1, Y: 1, Width: 20, Height: 8}))
	if must(child.Text(0, 0, "A海e\u0301B🌊", style)) != 5 {
		panic("bad fit")
	}
	must(child.Text(2, 1, "👩‍💻x", style))
	fmt.Printf("%s\x00%s\x00", must(screen.Snapshot()), must(screen.Render()))
	bg, fg := ui.Color(0x407080), ui.Color(0xff0000)
	check(child.Restyle(ui.Rect{X: 2, Width: 8, Height: 2}, ui.StylePatch{
		BG: &bg, Opacity: 128, Add: ui.Underline, Remove: ui.Dim}))
	fmt.Printf("%s\x00", must(screen.Render()))
	check(child.Restyle(ui.Rect{X: 1, Width: 1, Height: 1}, ui.StylePatch{FG: &fg, Opacity: 255}))
	fmt.Printf("%s\x00", must(screen.Render()))
	for _, high := range []bool{false, true} {
		t := must(ui.ThemeFromColors(0xfaf3e8, 0x414b60, 0xee7400, high))
		fmt.Printf("%d,%d,%d,%d,%d,%d\x00", t.BG, t.FG, t.Muted, t.Edge, t.Accent, t.Selected)
	}
	bare, held := "", 1
	spans := must(screen.Hints(ui.Rect{X: 1, Y: 5, Width: 10, Height: 1}, []ui.Hint{
		{Key: "Ctrl+E", Label: "export"},
		{Key: "F2", Label: "保存", Compact: &bare, Priority: 3},
		{Key: "?", Label: "help", Compact: &bare, Priority: 2},
	}, ui.HintStyle{Gap: 1, Alignment: ui.AlignRight, Pressed: &held}))
	for x, want := range map[int]int{0: -1, 1: 1, 8: -1, 9: 2} {
		if i, ok := spans.Hit(x); !spans[2].Compact || ok != (want >= 0) || ok && i != want {
			panic("bad shortcut row")
		}
	}
	fmt.Printf("%s\x00%s\x00", must(screen.Snapshot()), must(screen.Render()))
	layer := must(screen.CaptureLayer(ui.Rect{X: 2, Y: 2, Width: 6, Height: 2}))
	defer layer.Close()
	check(screen.Clear(0x101820))
	must(screen.Text(0, 1, "..海.....", style))
	must(screen.Text(0, 4, "............", style))
	check(screen.DrawLayer(ui.Rect{X: 3, Y: 1, Width: 6, Height: 2}, layer, ui.LayerOptions{}))
	check(screen.DrawLayer(ui.Rect{X: 1, Y: 4, Width: 4, Height: 2}, layer, ui.LayerOptions{SourceX: 2, SkipSpaces: true}))
	fmt.Printf("%s\x00%s\x00", must(screen.Snapshot()), must(screen.Render()))
	check(screen.Clear(0x101820))
	validation := ui.FormRow{Label: "名", Message: "重複", Status: ui.FormInvalid, MinInput: 6}
	for i, area := range []ui.Rect{{X: 2, Y: 1, Width: 10, Height: 2}, {X: 1, Y: 4, Width: 11, Height: 2}} {
		form := must(screen.FormRow(area, validation))
		if form != must(ui.MeasureFormRow(area.Width, area.Height, validation)) || form.Stacked != (i == 0) || form.Height != 3-i {
			panic("bad form layout")
		}
		must(screen.Text(area.X+form.Input.X, area.Y+form.Input.Y, "Ada", style))
	}
	fmt.Printf("%s\x00%s\x00", must(screen.Snapshot()), must(screen.Render()))

	check(screen.Clear(0x101820))
	strip := must(screen.View(ui.Rect{X: 1, Y: 1, Width: 10, Height: 5}))
	harbor := must(ui.ThemePreset(ui.PresetHarbor))
	divider := must(harbor.DesignStyle(ui.RoleKeycap, ui.StateFocused))
	actions := []ui.Hint{
		{Key: "e\u0301", Label: "編集"},
		{Key: "海", Label: "Go", Compact: &bare},
		{Key: "?", Label: "Help"},
	}
	zero, hovered, selected, pressed, separator := 0, 0, 1, 2, "·"
	opts := ui.HintBarOptions{
		Variant: ui.HintToolbar, Alignment: ui.AlignCenter, Wrap: true, Padding: &zero, Separator: &separator,
		Theme: &harbor, Primary: &zero, Trailing: &selected, Hovered: &hovered, Selected: &selected, Pressed: &pressed, Disabled: []int{2},
		Surface: &ui.Style{FG: harbor.Muted, BG: harbor.BG, Attrs: ui.Reverse},
		Label:   &ui.Style{FG: 0xabcdef, BG: 0x123456, Attrs: ui.Italic}, Divider: &divider,
	}
	for _, area := range []ui.Rect{{Width: 20, Height: 4}, {Y: 4, Width: 20, Height: 1}} {
		layout := must(strip.HintBar(area, actions, opts))
		if layout.Background != harbor.Muted {
			panic("wrong reversed background")
		}
		for y := 0; y < area.Height; y++ {
			for x := 0; x < 10; x++ {
				if index, ok := layout.Hit(x, y); ok {
					fmt.Print(index)
				} else {
					fmt.Print(".")
				}
			}
		}
		fmt.Print("\x00")
	}
	for i, caption := range []string{"Play", "Pause"} {
		area := ui.Rect{Y: i * 6, Width: 12, Height: 1}
		items := []ui.Hint{{Key: "P", Label: caption}, {Key: "Q"}}
		bar := must(screen.HintBar(area, items, ui.HintBarOptions{Reserve: []int{7}}))
		if _, hit := bar.Hit(6, 0); hit != (i == 1) || bar.Slots[1].Bounds.X != 9 {
			panic("wrong reserved width")
		}
	}
	fmt.Printf("%s\x00%s\x00", must(screen.Snapshot()), must(screen.Render()))
}
