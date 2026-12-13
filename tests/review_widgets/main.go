// Independent Go consumer for review_parity.py.
package main

import (
	_ "embed"
	"fmt"

	ui "github.com/Aero123421/tidal-kit/bindings/go/v2"
)

//go:embed review.patch
var patch string

func check(err error) {
	if err != nil {
		panic(err)
	}
}

func must[T any](value T, err error) T {
	check(err)
	return value
}

type widget interface {
	Draw(*ui.Surface, ui.Rect, ui.Theme) error
}

func main() {
	screen := must(ui.New(1, 1))
	defer screen.Close()
	emit := func() {
		fmt.Println(must(screen.Snapshot()))
		fmt.Printf("\x00%s\x00", must(screen.Render()))
	}
	frame := func(v widget, w, h int) {
		check(screen.Resize(w, h))
		check(v.Draw(screen, screen.Area(), ui.DefaultTheme()))
		emit()
	}

	palette := must(ui.NewCommandPalette([]ui.PaletteCommand{
		{Title: "Open"},
		{Title: "Delete 海", DisabledReason: "Read only", Aliases: []string{"Équipe"}},
		{Title: "Review 👩‍💻", Shortcut: "Ctrl+R", Aliases: []string{"inspect", "Équipe"}},
	}))
	defer palette.Close()
	var parser ui.Parser
	send := func(bytes string, kind ui.CommandKind, index int) {
		var result ui.CommandResult
		for _, b := range []byte(bytes) {
			parser.Feed([]byte{b}, func(e ui.Event) { result = must(palette.Handle(e)) })
		}
		if result.Kind != kind || (index >= 0 && result.Index != index) {
			panic(fmt.Sprintf("unexpected result for %q: %+v", bytes, result))
		}
	}
	selection := func(count, want int) {
		index, ok, err := palette.Selected()
		check(err)
		if !ok || index != want || must(palette.Count()) != count {
			panic("wrong command selection")
		}
	}
	send("\x1b[200~éq\x1b[201~", ui.CommandChanged, -1)
	selection(2, 1)
	send("\r", ui.CommandDisabled, 1)
	frame(palette, 48, 6)
	send("\x1b[B\r", ui.CommandChosen, 2)
	frame(palette, 8, 2)
	frame(palette, 48, 6)
	send("\x1b[200~bad\r\x1b[201~", ui.CommandRejected, -1)
	send("\r", ui.CommandRejected, -1)
	if must(palette.Query()) != "éq" {
		panic("rejected paste changed query")
	}
	frame(palette, 48, 6)
	check(palette.Reset())
	selection(3, 0)
	if must(palette.Query()) != "" {
		panic("reset left a query")
	}
	frame(palette, 48, 6)

	view := must(ui.NewDiffView(patch))
	defer view.Close()
	info := must(view.Info())
	if info.Files != 1 || info.Hunks != 2 || info.Additions != 3 || info.Deletions != 2 || info.Rows != 8 {
		panic(info)
	}
	move := func(e ui.Event) {
		if !must(view.Handle(e)) {
			panic("diff did not move")
		}
	}
	parser.Feed([]byte("jjj"), move)
	frame(view, 84, 10)
	check(view.SetSplit(true))
	for _, w := range []int{84, 71, 1, 72, 84} {
		h := 10
		if w == 1 {
			h = 1
		}
		if w == 72 && (!must(view.SelectRow(7)) || !must(view.Find("NEW", false))) {
			panic("expected a wrapped hit on the added line")
		}
		frame(view, w, h)
		if w == 72 {
			check(view.ClearMatch())
		}
		info = must(view.Info())
		if info.Split != (w >= 72) || !info.HasSelection || info.Selected != 3 || !info.HasHunk || info.Hunk != 0 {
			panic(info)
		}
	}
	parser.Feed([]byte("n"), move)
	check(view.SetSplit(false))
	frame(view, 84, 10)
	info = must(view.Info())
	if info.Split || !info.HasSelection || info.Selected != 5 || !info.HasHunk || info.Hunk != 1 {
		panic(info)
	}
	// Hit each side of a replacement, then the overview in both layouts.
	check(view.SetSplit(true))
	for _, click := range []struct{ width, x, y, row, hunk int }{
		{84, 12, 3, 2, 0},
		{84, 54, 3, 3, 0},
		{84, 82, 0, 5, 1},
		{71, 66, 0, 0, 0},
	} {
		check(screen.Resize(click.width, 10))
		check(view.DrawDusk(screen, screen.Area()))
		if !must(view.SelectAt(click.x, click.y)) {
			panic(click)
		}
		check(view.DrawDusk(screen, screen.Area()))
		info = must(view.Info())
		if info.Split != (click.width >= 72) || !info.HasSelection || info.Selected != click.row || !info.HasHunk || info.Hunk != click.hunk {
			panic(info)
		}
		emit()
	}

	bars := []ui.Bar{{Up: 10, Down: 5}, {Down: 2}, {Up: 1, Down: 1, Muted: true}, {}}
	selected := 1
	for _, width := range []int{16, 3} {
		check(screen.Resize(width, 10))
		grouped := width < len(bars)
		plot := must(screen.DivergingBars(screen.Area(), bars, ui.BarOptions{
			Selected: &selected, Logarithmic: grouped, Monochrome: grouped,
		}))
		band, ok := plot.Band(selected)
		if !ok {
			panic(plot)
		}
		first, end, ok := plot.At(band.X+band.Width-1, plot.Axis)
		if !ok || end != 2 || (grouped && first != 0) || (!grouped && first != 1) {
			panic(plot)
		}
		emit()
	}
}
