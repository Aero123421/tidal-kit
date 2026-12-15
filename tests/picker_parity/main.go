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
	screen := must(ui.New(46, 7))
	defer screen.Close()
	area := ui.Rect{X: 3, Y: 1, Width: 55, Height: 8}
	p := must(ui.NewMultiPicker([]string{"east", "東京", "west", "東京", "京橋", "north"}))
	defer p.Close()
	check(p.SetChecked(5, true))
	steps := []ui.Event{
		{Kind: ui.Key, Code: ui.Char, Rune: '京'},
		{Kind: ui.Key, Code: ui.F2},
		{Kind: ui.Key, Code: ui.Down, Mods: ui.Shift},
		{Kind: ui.Key, Code: ui.Down, Mods: ui.Shift},
		{Kind: ui.Key, Code: ui.Up, Mods: ui.Shift},
		{Kind: ui.Key, Code: ui.Char, Rune: '橋'},
		{Kind: ui.Key, Code: ui.F3},
		{Kind: ui.Key, Code: ui.F2},
		{Kind: ui.Key, Code: ui.Down},
		{Kind: ui.Key, Code: ui.Escape},
		{Kind: ui.Key, Code: ui.Enter},
	}
	for _, event := range steps {
		if event.Code == ui.F3 {
			check(p.SetReviewEnabled(true))
		}
		expected := ui.PickChanged
		if event.Code == ui.Enter {
			expected = ui.PickConfirmed
		}
		if must(p.Handle(event)).Kind != expected {
			panic("unexpected picker result")
		}
		check(p.Draw(screen, area, true, ui.DefaultTheme()))
		if must(p.Confirmation()) != ui.ConfirmChecked {
			panic("missing checked set")
		}
		index, ok, err := p.Selected()
		check(err)
		if !ok {
			panic("missing highlight")
		}
		fmt.Printf("%d,%d", must(p.Count()), index)
		for _, id := range must(p.Checked()) {
			fmt.Printf(",%d", id)
		}
		fmt.Printf("\x00%s\x00%s\x00", must(screen.Snapshot()), must(screen.Render()))
	}
	check(p.Reset())
	compact := ui.Rect{X: 3, Y: 1, Width: 32, Height: 1}
	must(p.Handle(ui.Event{Kind: ui.Key, Code: ui.Char, Rune: '東'}))
	check(p.Draw(screen, compact, true, ui.DefaultTheme()))
	must(p.Handle(ui.Event{Kind: ui.Key, Code: ui.Down}))
	index, ok, err := p.Selected()
	check(err)
	if !ok || index != 3 || must(p.Confirmation()) != ui.ConfirmStale {
		panic("compact preview must wait for repaint")
	}
	check(p.Draw(screen, compact, true, ui.DefaultTheme()))
	if must(p.Confirmation()) != ui.ConfirmCurrent || len(must(p.Checked())) != 0 {
		panic("confirmation must not toggle a check")
	}
}
