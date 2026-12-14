//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

import (
	"math"
	"sync"
	"testing"
)

func TestCanvasNested(t *testing.T) {
	s := surface(t)
	check(t, s.Resize(13, 3))
	_, err := s.Text(5, 1, "Preview", Style{})
	check(t, err)
	outer, err := s.View(Rect{0, 0, 6, 100})
	check(t, err)
	v, err := outer.Inset(1, 1)
	check(t, err)
	child, err := v.View(Rect{0, 0, math.MaxInt32, math.MaxInt32})
	check(t, err)
	if child.Bounds() != (Rect{1, 1, 4, 1}) || child.Area() != (Rect{0, 0, 4, 1}) || outer.Bounds() != (Rect{0, 0, 6, 3}) {
		t.Fatal(child.Bounds(), child.Area(), outer.Bounds())
	}
	n, err := child.Text(0, 0, "Ready 🌊", Style{})
	check(t, err)
	snap, err := s.Snapshot()
	check(t, err)
	if n != 4 || snap != "             \n ReadPreview \n             " {
		t.Fatalf("%d %q", n, snap)
	}
	n, err = child.TextN(1, 0, 3, "🌊海", Style{})
	check(t, err)
	cell, ok, err := child.CellAt(1, 0)
	check(t, err)
	if n != 2 || !ok || cell.Text() != "🌊" {
		t.Fatal(n, cell, ok)
	}
	for _, p := range [][2]int{{-1, 0}, {4, 0}, {0, 1}, {0, math.MaxInt}} {
		if _, ok, err := child.CellAt(p[0], p[1]); ok || err != nil {
			t.Fatal(p, ok, err)
		}
	}
	empty, err := child.View(Rect{math.MaxInt32, 0, 4, 1})
	check(t, err)
	flat, err := child.Inset(0, math.MaxInt32)
	check(t, err)
	if empty.Bounds() != (Rect{5, 1, 0, 1}) || flat.Bounds() != (Rect{1, 2, 4, 0}) {
		t.Fatal(empty.Bounds(), flat.Bounds())
	}
	frame(t, s)
	for _, c := range []Canvas{empty, flat} {
		check(t, c.Fill(0, 0, 9, 9, 'x', Style{}))
		check(t, c.Label(c.Area(), "!", AlignLeft, DefaultTheme()))
		check(t, c.Button(Rect{0, 0, 4, 4}, "!", true, DefaultTheme()))
		check(t, c.Progress(0, 0, 9, 1, 0xffffff, 0))
		n, err := c.Text(0, 0, "!", Style{})
		check(t, err)
		if n != 0 {
			t.Fatal(n)
		}
	}
	if out := frame(t, s); len(out) != 0 {
		t.Fatalf("empty view drew %q", out)
	}
}

func TestCanvasControls(t *testing.T) {
	s := surface(t)
	check(t, s.Fill(0, 0, 40, 8, '#', Style{}))
	v, err := s.View(Rect{2, 1, 7, 6})
	check(t, err)
	check(t, v.Fill(0, 0, 100, 100, ' ', Style{}))
	th := DefaultTheme()
	check(t, v.Label(Rect{1, 0, 50, 1}, "x", AlignRight, th))
	check(t, v.LabelStyle(Rect{1, 1, 50, 1}, "y", AlignRight, Style{Attrs: Italic}))
	check(t, v.Button(Rect{0, 2, 50, 1}, "go", true, th))
	check(t, v.ButtonState(Rect{0, 3, 50, 1}, "go", ButtonPressed, th))
	check(t, v.Checkbox(Rect{0, 4, 50, 1}, "yes", true, ButtonFocused, th))
	check(t, v.Progress(0, 5, 50, 1, th.Accent, th.BG))
	check(t, v.Progress(0, 6, 50, 1, th.Accent, th.BG))
	_, err = v.Text(0, 6, "outside", Style{})
	check(t, err)
	for y := 0; y < 8; y++ {
		for x := 0; x < 40; x++ {
			cell, ok, err := s.CellAt(x, y)
			check(t, err)
			inside := x >= 2 && x < 9 && y >= 1 && y < 7
			if !ok || (cell.Text() == "#") == inside {
				t.Fatal(x, y, cell)
			}
		}
	}
	for y, want := range map[int]string{0: "x", 1: "y", 5: "█"} {
		cell, _, err := v.CellAt(6, y)
		check(t, err)
		if cell.Text() != want {
			t.Fatal(cell, want)
		}
	}
}

func TestCanvasTextPanes(t *testing.T) {
	s := surface(t)
	check(t, s.Resize(10, 8))
	check(t, s.Fill(0, 0, 10, 8, '#', Style{}))
	parent, err := s.View(Rect{1, 1, 7, 6})
	check(t, err)
	c, err := parent.View(Rect{1, 0, 100, 100})
	check(t, err)
	const text = "海「空」へ"
	if n, err := WrappedHeight(text, c.Area().Width, MaxText, WrapProse); err != nil || n != 3 {
		t.Fatal(n, err)
	}
	if n, err := c.WrappedText(Rect{0, 0, 100, 2}, text, 1, WrapProse, Style{}); err != nil || n != 2 {
		t.Fatal(n, err)
	}
	if n, err := c.Paragraph(Rect{0, 2, 100, 1}, "ok\nhide", DefaultTheme()); err != nil || n != 1 {
		t.Fatal(n, err)
	}
	if n, err := c.Markdown(Rect{0, 3, 100, 2}, "skip\nshow", 1, DefaultTheme()); err != nil || n != 1 {
		t.Fatal(n, err)
	}
	const line = "\x1b[1m海\tA海X"
	opts := ANSIOptions{Scroll: 1, TabStop: 4}
	if n, err := ANSIWidth(line, opts.TabStop); err != nil || n != 8 {
		t.Fatal(n, err)
	}
	if n, err := c.ANSILine(0, 5, 100, line, opts); err != nil || n != 6 {
		t.Fatal(n, err)
	}
	if cell, ok, err := c.CellAt(0, 5); err != nil || !ok || cell.Style.Attrs&Bold == 0 {
		t.Fatal(cell, err)
	}
	if n, err := c.ANSILine(0, 6, 100, line, opts); err != nil || n != 0 {
		t.Fatal(n, err)
	}
	want := "##########\n##「空」##\n##へ######\n##ok######\n##show  ##\n##      ##\n##   A海##\n##########"
	if snap, err := s.Snapshot(); err != nil || snap != want {
		t.Fatalf("%q %v", snap, err)
	}
}

func TestCanvasDocument(t *testing.T) {
	s := surface(t)
	check(t, s.Resize(10, 4))
	check(t, s.Fill(0, 0, 10, 4, '#', Style{}))
	c, err := s.View(Rect{1, 1, 6, 2})
	check(t, err)
	local := Rect{1, 0, 10, 10}
	const first = 1
	d, err := NewDocument("intro\nA海B空\nXYZ", 6, WrapGlyph)
	check(t, err)
	defer d.Close()
	link := DocumentSpan{Start: 11, End: 14, Tag: 7, Style: Style{Attrs: Underline}}
	check(t, d.SetSpans([]DocumentSpan{link}))
	mark := DocumentSpan{Start: 11, End: 14, Style: Style{BG: 0x123456}}
	// The clipped last column cannot show even half of the link.
	if n, err := c.DrawDocument(local, d, first, Style{}, &mark); err != nil || n != 2 {
		t.Fatal(n, err)
	}
	if got, err := s.Snapshot(); err != nil || got != "##########\n##A海B####\n##XYZ#####\n##########" {
		t.Fatal(got, err)
	}
	pane, err := c.View(local)
	check(t, err)
	check(t, pane.Fill(0, 0, 5, 2, '#', Style{}))
	check(t, d.Reflow(pane.Area().Width, WrapGlyph))
	if n, err := c.DrawDocument(local, d, first, Style{}, &mark); err != nil || n != 2 {
		t.Fatal(n, err)
	}
	if got, err := s.Snapshot(); err != nil || got != "##########\n##A海B####\n##空######\n##########" {
		t.Fatal(got, err)
	}
	bounds := pane.Bounds()
	for _, x := range []int{2, 3} {
		const y = 2
		cell, ok, err := s.CellAt(x, y)
		if err != nil || !ok || cell.Style != mark.Style {
			t.Fatal(cell, err)
		}
		hit, ok, err := d.Hit(x-bounds.X, first+(y-bounds.Y))
		if err != nil || !ok || hit != (DocumentHit{11, 14, 7}) {
			t.Fatal(hit, err)
		}
	}
	if _, err := c.DrawDocument(local, d, first, Style{}, &DocumentSpan{End: 8}); err != ErrRange {
		t.Fatal(err) // inside the UTF-8 encoding of 海
	}
	check(t, s.Resize(12, 4))
	if _, err := c.DrawDocument(local, d, first, Style{}, nil); err != ErrClosed {
		t.Fatal(err)
	}
}

func TestCanvasRestyle(t *testing.T) {
	s := surface(t)
	base := Style{FG: 0x123456, Attrs: Italic | Dim}
	_, err := s.Text(1, 0, "A海B", base)
	check(t, err)
	frame(t, s)
	bg := Color(0xffffff)
	patch := StylePatch{BG: &bg, Opacity: 128, Add: Bold, Remove: Italic | Bold}
	v, err := s.View(Rect{2, 0, 2, 1})
	check(t, err)
	check(t, v.Restyle(Rect{1, 0, 20, 1}, patch))
	check(t, s.Restyle(Rect{2, 0, 1, 1}, patch))
	if len(frame(t, s)) != 0 {
		t.Fatal("patched half a glyph")
	}
	check(t, v.Restyle(Rect{0, 0, 20, 3}, patch))
	want := Style{FG: base.FG, BG: 0x808080, Attrs: Bold | Dim}
	for i, r := range []string{"A", "海", "", "B"} {
		cell, ok, err := s.CellAt(i+1, 0)
		check(t, err)
		style := base
		if i == 1 || i == 2 {
			style = want
		}
		if !ok || cell.Text() != r || cell.Style != style {
			t.Fatal(i, cell, style)
		}
	}
	if len(frame(t, s)) == 0 {
		t.Fatal("missing restyle diff")
	}
	black := Color(0)
	check(t, s.Restyle(v.Bounds(), StylePatch{FG: &black, Opacity: 255}))
	check(t, v.Restyle(v.Area(), StylePatch{BG: &black, Remove: Dim}))
	cell, _, err := v.CellAt(0, 0)
	check(t, err)
	if cell.Style != (Style{BG: want.BG, Attrs: Bold}) {
		t.Fatal(cell)
	}
}

func TestCanvasInvalid(t *testing.T) {
	s := surface(t)
	v, err := s.View(s.Area())
	check(t, err)
	bad := Rect{X: -1}
	_, surfaceErr := s.View(bad)
	_, childErr := v.View(bad)
	_, insetErr := v.Inset(-1, 0)
	_, textErr := v.TextN(0, 0, -1, "?", Style{})
	_, lineErr := v.ANSILine(0, 10, 1, "?", ANSIOptions{Scroll: -1})
	_, paragraphErr := v.Paragraph(bad, "?", DefaultTheme())
	_, wrapErr := v.WrappedText(Rect{}, "?", 0, WrapNone, Style{})
	_, markdownErr := v.Markdown(Rect{}, "?", -1, DefaultTheme())
	color := Color(math.MaxUint32)
	frame(t, s)
	for i, err := range []error{
		surfaceErr, childErr, insetErr, textErr, lineErr, paragraphErr, wrapErr, markdownErr,
		v.Fill(1, -1, 0, 0, '!', Style{}), v.Progress(2, 0, 1, math.NaN(), 0, 0),
		v.Label(bad, "!", AlignLeft, DefaultTheme()), v.Checkbox(v.Area(), "!", false, 5, Theme{}),
		v.Restyle(bad, StylePatch{}), v.Restyle(v.Area(), StylePatch{BG: &color}),
		s.Restyle(v.Area(), StylePatch{FG: &color}), v.Restyle(v.Area(), StylePatch{Opacity: -1}),
		s.Restyle(v.Area(), StylePatch{Opacity: 256}), s.Restyle(v.Area(), StylePatch{Add: 64}),
		s.Restyle(v.Area(), StylePatch{Remove: 128}),
	} {
		if err != ErrRange {
			t.Fatal(i, err)
		}
	}
	if len(frame(t, s)) != 0 {
		t.Fatal("invalid draw changed grid")
	}
}

func TestCanvasLifetime(t *testing.T) {
	s := surface(t)
	old, err := s.View(s.Area())
	check(t, err)
	alias := *s
	check(t, alias.Resize(40, 8))
	check(t, old.Fill(0, 0, 1, 1, '!', Style{}))
	check(t, alias.Resize(2, 2))
	check(t, alias.Resize(40, 8))
	if _, err := old.Text(0, 0, "stale", Style{}); err != ErrClosed {
		t.Fatal(err)
	}
	fresh, err := s.View(s.Area())
	check(t, err)
	check(t, fresh.Fill(0, 0, 1, 1, '!', Style{}))
	check(t, alias.Close())
	for _, v := range []Canvas{{}, old, fresh} {
		_, err := v.View(Rect{})
		_, _, cellErr := v.CellAt(0, 0)
		if err != ErrClosed || cellErr != ErrClosed || v.Bounds() != (Rect{}) || v.Restyle(Rect{}, StylePatch{}) != ErrClosed {
			t.Fatal(err, cellErr, v.Bounds())
		}
	}
}

func TestCanvasConcurrentResize(t *testing.T) {
	s := surface(t)
	v, err := s.View(s.Area())
	check(t, err)
	var wg sync.WaitGroup
	wg.Add(1)
	go func() {
		defer wg.Done()
		for i := 0; i < 500; i++ {
			if _, err := v.Text(0, 0, "old", Style{}); err == ErrClosed {
				return
			} else if err != nil {
				t.Error(err)
				return
			}
		}
	}()
	check(t, s.Resize(4, 1))
	check(t, s.Fill(0, 0, 4, 1, '#', Style{}))
	wg.Wait()
	snap, err := s.Snapshot()
	check(t, err)
	if snap != "####" {
		t.Fatal(snap)
	}
}

func BenchmarkCanvas(b *testing.B) {
	s, err := New(40, 8)
	if err != nil {
		b.Fatal(err)
	}
	defer s.Close()
	th := DefaultTheme()
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		v, _ := s.View(Rect{1, 0, 38, 6})
		row, _ := v.Inset(1, 1)
		_, _ = row.Text(0, 0, "Ready 🌊", Style{})
		_ = row.Label(Rect{0, 1, 20, 1}, "Name", AlignLeft, th)
		_ = row.Checkbox(Rect{0, 2, 20, 1}, "Details", true, ButtonFocused, th)
		_ = row.Restyle(row.Area(), StylePatch{BG: &th.Accent, Opacity: 70})
		_, _, _ = row.CellAt(0, 0)
	}
}
