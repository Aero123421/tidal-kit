//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

import (
	"strings"
	"testing"
)

func TestIndexedANSIVisibleColumns(t *testing.T) {
	const text = "\x1b]8;;https://secret.invalid\aS\x00\x1b[31mt\x1b[0mArT\x1b]8;;\a\t東\x1b[1m京\x1b[0mK!\x1b[2J\nnext"
	line, err := NewIndexedANSILine(text, 0)
	check(t, err)
	defer line.Close()
	if w, err := line.Width(); w != 14 || err != nil {
		t.Fatal(w, err)
	}
	for q, want := range map[string][2]int{"start": {0, 5}, "   東": {5, 10}, "東京k": {8, 13}} {
		a, b, ok, err := line.Find(q)
		if !ok || err != nil || [2]int{a, b} != want {
			t.Fatal(q, a, b, ok, err)
		}
	}
	for _, q := range []string{"", "secret", "31m", "next", "\x00"} {
		if a, b, ok, err := line.Find(q); a != 0 || b != 0 || ok || err != nil {
			t.Fatal(q, a, b, ok, err)
		}
	}
	s, err := New(8, 2)
	check(t, err)
	defer s.Close()
	check(t, s.Fill(0, 0, 8, 2, '#', Style{}))
	pane, err := s.View(Rect{1, 0, 5, 1})
	check(t, err)
	base := Style{FG: 0xeeeeee, BG: 0x123456, Attrs: Italic}
	opts := IndexedANSIOptions{Style: base, Scroll: 8, Colors: ANSIPlain, Ellipsis: true, Highlight: &ANSIHighlight{Start: 8, End: 12}}
	if n, err := pane.IndexedANSILine(0, 1, 9, line, opts); n != 0 || err != nil {
		t.Fatal(n, err)
	}
	if n, err := pane.IndexedANSILine(0, 0, 9, line, opts); n != 5 || err != nil {
		t.Fatal(n, err)
	}
	if text, err := s.Snapshot(); text != "#東京…##\n########" || err != nil {
		t.Fatal(text, err)
	}
	for _, x := range []int{1, 3} {
		cell, ok, err := s.CellAt(x, 0)
		if err != nil || !ok || cell.Style != (Style{FG: base.BG, BG: base.FG}) {
			t.Fatal(x, cell, err)
		}
	}
	frame(t, s)
	_, err = pane.IndexedANSILine(0, 0, 5, line, opts)
	check(t, err)
	if len(frame(t, s)) != 0 {
		t.Fatal("unchanged indexed line dirtied the grid")
	}
	opts.Scroll = 9
	opts.Highlight.Style = &Style{FG: 1, BG: 2, Attrs: Underline}
	if n, err := s.IndexedANSILine(0, 1, 5, line, opts); n != 5 || err != nil {
		t.Fatal(n, err)
	}
	if cell, ok, err := s.CellAt(1, 1); !ok || err != nil || cell.Style != *opts.Highlight.Style {
		t.Fatal(cell, err)
	}
	if cell, ok, err := s.CellAt(4, 1); !ok || err != nil || cell.Text() != "!" {
		t.Fatal(cell, err)
	}
	check(t, s.Resize(1, 1))
	if _, err := pane.IndexedANSILine(0, 0, 5, line, opts); err != ErrClosed {
		t.Fatal(err)
	}
	if n, err := s.IndexedANSILine(0, 0, 5, line, opts); n != 1 || err != nil {
		t.Fatal(n, err)
	}
	check(t, line.Close())
	if text, err := s.Snapshot(); text != "…" || err != nil {
		t.Fatal(text, err)
	}
}

func TestIndexedANSIFindOptions(t *testing.T) {
	line, err := NewIndexedANSILine("海K\tK\x1b[31mK\nK", 4)
	check(t, err)
	defer line.Close()
	exact := ANSIFindOptions{CaseSensitive: true}
	last := ANSIFindOptions{Backward: true}
	for _, tc := range []struct {
		q          string
		opts       ANSIFindOptions
		start, end int
	}{
		{"k", exact, 0, 0},
		{"K", exact, 4, 5},
		{"kk", last, 4, 6},
		{"K", last, 5, 6},
		{"", last, 0, 0},
		{"k", ANSIFindOptions{}, 2, 3},
	} {
		start, end, ok, err := line.FindWithOptions(tc.q, tc.opts)
		if err != nil || ok != (tc.end != 0) || start != tc.start || end != tc.end {
			t.Fatalf("%+v: got [%d,%d), ok=%t, err=%v", tc, start, end, ok, err)
		}
	}
}

func TestIndexedANSIPan(t *testing.T) {
	const columns = 10
	text := "\x1b[1;7;32;41m" + strings.Repeat("a", 9000) + "\t海\x1b[m!"
	line, err := NewIndexedANSILine(text, 8)
	check(t, err)
	defer line.Close()
	s := surface(t)
	for _, colors := range []ANSIColors{ANSIAll, ANSIForeground, ANSIPlain} {
		for _, scroll := range []int{9001, 4095, 0, 8997, 9009, 9011, 1<<31 - 1} {
			check(t, s.Clear(0))
			n, err := s.ANSILine(0, 0, columns, text, ANSIOptions{TabStop: 8, Scroll: scroll, Colors: colors})
			check(t, err)
			got, err := s.IndexedANSILine(0, 1, columns, line, IndexedANSIOptions{Scroll: scroll, Colors: colors})
			if got != n || err != nil {
				t.Fatal(scroll, got, n, err)
			}
			for x := 0; x < columns; x++ {
				top, _, err := s.CellAt(x, 0)
				check(t, err)
				bottom, _, err := s.CellAt(x, 1)
				check(t, err)
				if top != bottom {
					t.Fatal(colors, scroll, x, top, bottom)
				}
			}
		}
	}
}

func TestIndexedANSILimitsAndClose(t *testing.T) {
	for _, stop := range []int{-1, 256} {
		if _, err := NewIndexedANSILine("", stop); err != ErrRange {
			t.Fatal(stop, err)
		}
	}
	empty, err := NewIndexedANSILine("", 0)
	check(t, err)
	if w, err := empty.Width(); w != 0 || err != nil {
		t.Fatal(w, err)
	}
	check(t, empty.Close())
	text := strings.Repeat("a", MaxText)
	if _, err := NewIndexedANSILine("\n"+text, 4); err != ErrRange {
		t.Fatal(err)
	}
	line, err := NewIndexedANSILine(text, 4)
	check(t, err)
	defer line.Close()
	if w, err := line.Width(); w != MaxText || err != nil {
		t.Fatal(w, err)
	}
	if a, b, ok, err := line.Find(text[:MaxQueryBytes]); a != 0 || b != MaxQueryBytes || !ok || err != nil {
		t.Fatal(a, b, ok, err)
	}
	for _, q := range []string{text[:MaxQueryBytes+1], "\xff"} {
		if _, _, _, err := line.Find(q); err != ErrRange {
			t.Fatal(err)
		}
	}
	s := surface(t)
	frame(t, s)
	for _, opts := range []IndexedANSIOptions{
		{Scroll: -1}, {Colors: 3}, {Style: Style{FG: 1 << 24}},
		{Highlight: &ANSIHighlight{Start: -1}},
		{Highlight: &ANSIHighlight{Start: 2, End: 1}},
		{Highlight: &ANSIHighlight{End: MaxText + 1}},
		{Highlight: &ANSIHighlight{End: 1, Style: &Style{Attrs: 64}}},
	} {
		if _, err := s.IndexedANSILine(0, 0, 1, line, opts); err != ErrRange {
			t.Fatal(opts, err)
		}
	}
	if len(frame(t, s)) != 0 {
		t.Fatal("invalid arguments changed the grid")
	}
	alias := *line
	check(t, alias.Close())
	for _, closed := range []*IndexedANSILine{line, &alias, {}, nil} {
		check(t, closed.Close())
		if _, err := closed.Width(); err != ErrIndexedANSIClosed {
			t.Fatal(err)
		}
		if _, _, _, err := closed.Find("a"); err != ErrIndexedANSIClosed {
			t.Fatal(err)
		}
		if _, err := s.IndexedANSILine(0, 0, 1, closed, IndexedANSIOptions{}); err != ErrIndexedANSIClosed {
			t.Fatal(err)
		}
	}
}

func BenchmarkIndexedANSIPan(b *testing.B) {
	s, err := New(80, 1)
	if err != nil {
		b.Fatal(err)
	}
	defer s.Close()
	line, err := NewIndexedANSILine(strings.Repeat("a", MaxText), 0)
	if err != nil {
		b.Fatal(err)
	}
	defer line.Close()
	opts := IndexedANSIOptions{Highlight: &ANSIHighlight{Start: MaxText - 50, End: MaxText - 30}, Ellipsis: true}
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		opts.Scroll = MaxText - 80 - i%256
		if n, err := s.IndexedANSILine(0, 0, 80, line, opts); err != nil || n != 80 {
			b.Fatal(n, err)
		}
	}
}
