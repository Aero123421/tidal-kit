package main

import (
	"fmt"
	"strings"

	ui "github.com/Aero123421/tidal-kit/bindings/go/v2"
)

func must[T any](v T, err error) T {
	if err != nil {
		panic(err)
	}
	return v
}

func main() {
	overlap := must(ui.NewIndexedANSILine("aba\x1b[31mba ABA", 4))
	defer overlap.Close()
	for opts, want := range map[ui.ANSIFindOptions]int{
		{}:                                    0,
		{Backward: true}:                      6,
		{Backward: true, CaseSensitive: true}: 2,
	} {
		start, end, ok, err := overlap.FindWithOptions("aba", opts)
		if err != nil || !ok || start != want || end != want+3 {
			panic(fmt.Sprintf("%+v: got [%d,%d), ok=%t, err=%v", opts, start, end, ok, err))
		}
	}

	screen := must(ui.New(14, 2))
	defer screen.Close()
	first := must(ui.NewIndexedANSILine("!\t\x1b]0;hidden\x07\x1b[31mX\x00E\x1b[32mRR\x1b[0mOR海 details\nskip", 4))
	defer first.Close()
	second := must(ui.NewIndexedANSILine("\x1b[34m"+strings.Repeat("x", 12288)+"tail海", 4))
	defer second.Close()
	start, end, ok, err := first.Find("error海")
	if err != nil || !ok {
		panic("missing hit")
	}
	for _, word := range []string{"hidden", "skip"} {
		if _, _, ok, err := first.Find(word); err != nil || ok {
			panic("hidden text matched")
		}
	}
	base := ui.Style{FG: 0xffffff}
	mark := ui.Style{FG: 0x123456, BG: 0xabcdef, Attrs: ui.Bold}
	n := must(screen.IndexedANSILine(0, 0, 14, first, ui.IndexedANSIOptions{
		Style: base, Ellipsis: true, Highlight: &ui.ANSIHighlight{Start: start, End: end, Style: &mark},
	}))
	width := must(second.Width())
	m := must(screen.IndexedANSILine(0, 1, 14, second, ui.IndexedANSIOptions{
		Style: base, Colors: ui.ANSIForeground, Scroll: width - 14,
	}))
	cell := func(x, y int) ui.Style {
		c, ok, err := screen.CellAt(x, y)
		if err != nil || !ok {
			panic("no cell")
		}
		return c.Style
	}
	for _, x := range []int{5, 7, 10} {
		if cell(x, 0) != mark {
			panic("wrong highlight")
		}
	}
	fmt.Printf("%d|%d|%d|%d|%d|%d|%d|%d|%d\n%s\n\x00", must(first.Width()), start, end, n, width, m, cell(4, 0).FG, cell(7, 0).FG, cell(0, 1).FG, must(screen.Snapshot()))
}
