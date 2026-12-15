package main

import (
	"fmt"

	ui "github.com/Aero123421/tidal-kit/bindings/go/v2"
)

func check(err error) {
	if err != nil {
		panic(err)
	}
}

func must[T any](value T, err error) T {
	check(err)
	return value
}

func main() {
	screen := must(ui.New(16, 5))
	defer screen.Close()
	editor := must(ui.NewTextArea("a海\r\n東京　大阪", 64))
	defer editor.Close()
	area := ui.Rect{X: 2, Y: 1, Width: 12, Height: 3}
	draw := func() { check(editor.Draw(screen, area, true, ui.DefaultTheme())) }
	submission := func() {
		text, ok, err := editor.Submission()
		check(err)
		state := must(editor.SubmissionState())
		if ok && state == ui.SubmitReady {
			_, err = fmt.Printf("ready:%s\x00", text)
		} else if !ok && state == ui.SubmitRejected && text == "" {
			_, err = fmt.Print("blocked\x00")
		} else {
			panic("inconsistent submission state")
		}
		check(err)
	}
	frame := func() {
		submission()
		draw()
		s := must(editor.State())
		x, y, ok, err := screen.TextCursor()
		check(err)
		if !ok {
			panic("missing text cursor")
		}
		text := must(editor.Text())
		grid := must(screen.Snapshot())
		ansi := must(screen.Render())
		if len(must(screen.Render())) != 0 {
			panic("unchanged frame produced output")
		}
		_, err = fmt.Printf("%d,%d,%d,%d,%d,%d,%d\x00%s\x00%s\x00%s\x00",
			s.Row, s.Column, s.LineCount, s.SelectionStart, s.SelectionEnd, x, y, text, grid, ansi)
		check(err)
	}

	must(editor.Handle(ui.Event{Kind: ui.Key, Code: ui.Left, Mods: ui.Ctrl | ui.Shift}))
	if must(editor.Paste([]byte("bad"), true)) != ui.EditRejected {
		panic("truncated paste accepted")
	}
	frame()
	if must(editor.Paste([]byte("🚢\re\u0301\t42\r\nFin"), false)) != ui.EditEdited {
		panic("complete paste failed")
	}
	frame()
	must(editor.Handle(ui.Event{Kind: ui.Key, Rune: 'z', Mods: ui.Ctrl}))
	frame()
	must(editor.Handle(ui.Event{Kind: ui.Key, Rune: 'z', Mods: ui.Ctrl | ui.Shift}))
	frame()

	check(editor.Set("abc\nabcdefghij"))
	area = ui.Rect{X: 2, Y: 1, Width: 5, Height: 2}
	draw()
	must(editor.Handle(ui.Event{Kind: ui.Mouse, Button: ui.MouseLeft, Action: ui.Press, X: 2, Y: 1}))
	draw()
	must(editor.Handle(ui.Event{Kind: ui.Mouse, Button: ui.MouseLeft, Action: ui.Release, X: 2, Y: 1}))
	check(editor.Insert("Y"))
	frame()

	check(editor.Set("a海\r\ne\u0301\t東京"))
	start, end, found, err := ui.Find(must(editor.Text()), "E")
	check(err)
	if !found {
		panic("expected a folded match")
	}
	check(editor.SelectBytes(end, start))
	if must(editor.SelectedText()) != "e\u0301" {
		panic("split combining mark")
	}
	frame()
	check(editor.MoveTo(0, 2, true))
	frame()

	check(editor.Set("ks\n海Kſ\nkS"))
	for i := 0; i < 2; i++ {
		if !must(editor.Find("ks", ui.SearchOptions{Backward: true, IgnoreCase: true})) {
			panic("missing previous match")
		}
	}
	if must(editor.Modified()) {
		panic("search changed document")
	}
	frame()
	check(editor.Insert("A"))
	writing := must(editor.Revision())
	check(editor.Insert("B"))
	check(editor.MarkSaved(writing))
	if !must(editor.Modified()) {
		panic("new edits incorrectly marked saved")
	}
	frame()
	must(editor.Handle(ui.Event{Kind: ui.Key, Rune: 'z', Mods: ui.Ctrl}))
	if must(editor.Modified()) || must(editor.Revision()) != writing {
		panic("undo did not restore saved revision")
	}
	frame()

	if must(editor.Wrap()) != ui.WrapNone {
		panic("unexpected default wrap")
	}
	check(editor.SetWrap(ui.WrapWord))
	check(editor.Set("abc defg\r\n海\tZ"))
	saved := must(editor.Revision())
	check(editor.SelectBytes(13, 5))
	area.Width, area.Height = 6, 3
	height := func(width, maxRows int) int { return must(editor.HeightForWidth(width, maxRows)) }
	if must(editor.Wrap()) != ui.WrapWord || height(6, ui.MaxText) != 3 || height(0, ui.MaxText) != 0 ||
		height(6, 0) != 0 || height(6, 2) != 2 {
		panic("incorrect word wrap height")
	}
	frame()
	if height(12, ui.MaxText) != 2 {
		panic("incorrect wide height")
	}
	must(editor.Handle(ui.Event{Kind: ui.Key, Code: ui.Up, Mods: ui.Shift}))
	frame()
	check(editor.SetWrap(ui.WrapGlyph))
	frame()
	must(editor.Handle(ui.Event{Kind: ui.Key, Code: ui.Down, Mods: ui.Shift}))
	frame()
	area.Width = 12
	frame()
	check(editor.SetWrap(ui.WrapNone))
	if height(6, ui.MaxText) != 2 || must(editor.Modified()) || must(editor.Revision()) != saved {
		panic("wrap changed logical state")
	}

	const text = "a\r\n\U0001faeaक्षि"
	check(editor.Set(text))
	must(editor.Handle(ui.Event{Kind: ui.Key, Code: ui.Left, Mods: ui.Shift}))
	frame()
	must(editor.Handle(ui.Event{Kind: ui.Key, Code: ui.Delete}))
	frame()

	area.Width = 4
	check(editor.SetWrap(ui.WrapProse))
	check(editor.Set("海か\u3099。明日"))
	if must(editor.Wrap()) != ui.WrapProse || height(4, ui.MaxText) != 4 {
		panic("incorrect prose wrap height")
	}
	check(editor.SelectBytes(9, 9))
	must(editor.Handle(ui.Event{Kind: ui.Key, Code: ui.Left, Mods: ui.Shift}))
	frame()
	must(editor.Handle(ui.Event{Kind: ui.Key, Code: ui.Delete}))
	frame()

	revision := must(editor.Revision())
	if must(editor.Paste([]byte("bad"), true)) != ui.EditRejected {
		panic("truncated paste accepted")
	}
	submission()
	check(editor.MoveTo(0, 0, false))
	submission()
	must(editor.Paste(nil, false))
	submission()
	if !must(editor.AcknowledgeRejection()) || must(editor.AcknowledgeRejection()) ||
		must(editor.Revision()) != revision || !must(editor.Modified()) {
		panic("Keep did not preserve the draft")
	}
	submission()
	check(editor.Set(""))
	submission()

	for _, cluster := range must(ui.Graphemes(text)) {
		_, err := fmt.Printf("%s\x00", cluster)
		check(err)
	}

	check(editor.Set("OK\n下書"))
	must(editor.Handle(ui.Event{Kind: ui.Key, Code: ui.Left, Mods: ui.Shift}))
	paper := ui.Color(0x335577)
	sys := ui.DesignSystem{Styles: map[ui.DesignPart]ui.StylePatch{
		ui.PartField: {BG: &paper, Opacity: 128, Add: ui.Underline},
	}}
	for _, state := range []ui.DesignState{ui.StateFocused, ui.StateFocused | ui.StateDisabled, ui.StateFocused} {
		check(editor.DrawStyled(screen, ui.Rect{X: 2, Y: 1, Width: 12, Height: 3}, state, sys))
		_, err := fmt.Printf("%s\x00", must(screen.Render()))
		check(err)
		if len(must(screen.Render())) != 0 {
			panic("unchanged styled frame produced output")
		}
	}
}
