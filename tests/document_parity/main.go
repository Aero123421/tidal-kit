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
	screen := must(ui.New(14, 3))
	defer screen.Close()
	doc := must(ui.NewDocument("Send now\r\nTo 海 e\u0301ast!!", 12, ui.WrapWord))
	defer doc.Close()
	row, ok, err := doc.Row(1)
	check(err)
	if !ok {
		panic("missing scroll anchor")
	}
	m := must(doc.Find("E", row.Start, 1))[0]
	sel := must(doc.Selection(m.End, m.Start))
	fmt.Printf("%d,%d,%d,%d,%d\x00%s\x00", row.Start, m.Start, m.End, sel.Start, sel.End, must(doc.SelectedText(m.End, m.Start)))
	link := ui.Style{FG: 0x00aadd, Attrs: ui.Underline}
	check(doc.SetSpans([]ui.DocumentSpan{{Start: 13, End: 16, Style: link, Tag: 0x89abcdef}}))
	mark := &ui.DocumentSpan{Start: m.Start, End: m.End, Style: ui.Style{FG: 0xffffff, Attrs: ui.Reverse}}

	for _, size := range [][2]int{{12, 12}, {6, 5}} {
		check(doc.Reflow(size[0], ui.WrapWord))
		first, _, ok, err := doc.Locate(row.Start)
		check(err)
		if !ok {
			panic("missing row")
		}
		hit, ok, err := doc.Hit(4, first)
		check(err)
		if !ok {
			panic("missing link")
		}
		area := ui.Rect{X: 1, Y: 1, Width: size[1], Height: 2}
		draw := func() int { return must(doc.Draw(screen, area, first, ui.Style{FG: 0xffffff}, mark)) }
		count := draw()
		fmt.Printf("%d,%d,%d,%d,%d,%d\x00%s\x00%s\x00", must(doc.Rows()), first, hit.Start, hit.End, hit.Tag, count, must(screen.Snapshot()), must(screen.Render()))
		draw()
		if len(must(screen.Render())) != 0 {
			panic("unexpected redraw")
		}
	}
}
