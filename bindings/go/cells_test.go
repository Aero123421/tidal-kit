//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

import (
	"bytes"
	"strings"
	"testing"
)

func TestCellAtClusterAndStyle(t *testing.T) {
	s := surface(t)
	check(t, s.SetMode(Mono))
	style := Style{FG: 0x123456, BG: 0xa0b0c0, Attrs: Bold | Italic | Underline}
	const joined = "👩🏻‍❤️‍💋‍👨🏾"
	n, err := s.Text(1, 2, "e\u0301"+joined+"海", style)
	check(t, err)
	if n != 5 {
		t.Fatal(n)
	}
	for i, want := range []struct {
		text  string
		width int
	}{
		{"e\u0301", 1}, {joined, 2}, {"", 0}, {"海", 2}, {"", 0},
	} {
		c, ok, err := s.CellAt(i+1, 2)
		check(t, err)
		if !ok || c.Text() != want.text || c.Width != want.width || c.Style != style {
			t.Fatalf("column %d got %+v, text %q", i+1, c, c.Text())
		}
	}
	for _, pos := range [][2]int{{-1, 2}, {1, -1}, {40, 0}, {0, 8}} {
		if c, ok, err := s.CellAt(pos[0], pos[1]); ok || err != nil || c != (Cell{}) {
			t.Fatal(pos, c, ok, err)
		}
	}
	if out := frame(t, s); !bytes.Contains(out, []byte(joined)) {
		t.Fatalf("inspection lost pending text %q", out)
	}
	c, ok, err := s.CellAt(1, 2)
	check(t, err)
	if !ok || len(frame(t, s)) != 0 {
		t.Fatal("inspection dirtied grid")
	}
	check(t, s.Close())
	if c.Text() != "e\u0301" {
		t.Fatal("cell did not survive close")
	}
	if _, ok, err := s.CellAt(0, 0); ok || err != ErrClosed {
		t.Fatal(ok, err)
	}
}

func TestTextCursorUpdates(t *testing.T) {
	s := surface(t)
	absent := func() {
		t.Helper()
		if x, y, ok, err := s.TextCursor(); err != nil || ok || x != 0 || y != 0 {
			t.Fatal(x, y, ok, err)
		}
	}
	absent()
	check(t, s.SetTextCursor(0, 0))
	if x, y, ok, err := s.TextCursor(); err != nil || !ok || x != 0 || y != 0 {
		t.Fatal(x, y, ok, err)
	}
	frame(t, s)
	check(t, s.SetTextCursor(3, 2))
	for _, pos := range [][2]int{{-1, 2}, {1, -1}, {40, 0}, {0, 8}} {
		if err := s.SetTextCursor(pos[0], pos[1]); err != ErrRange {
			t.Fatal(pos, err)
		}
	}
	if x, y, ok, err := s.TextCursor(); err != nil || !ok || x != 3 || y != 2 {
		t.Fatal(x, y, ok, err)
	}
	if out := frame(t, s); string(out) != "\x1b[3;4H" || len(frame(t, s)) != 0 {
		t.Fatalf("cursor-only frame %q", out)
	}
	check(t, s.ClearTextCursor())
	absent()
	check(t, s.SetTextCursor(39, 7))
	check(t, s.Clear(0))
	absent()
	check(t, s.SetTextCursor(0, 0))
	check(t, s.Resize(8, 1))
	absent()
	check(t, s.Close())
	if _, _, _, err := s.TextCursor(); err != ErrClosed {
		t.Fatal(err)
	}
	if s.SetTextCursor(0, 0) != ErrClosed || s.ClearTextCursor() != ErrClosed {
		t.Fatal("closed cursor setters")
	}
}

type caretApp struct{ editor *TextArea }

func (a caretApp) Event(Event) Action { return Ignore }
func (a caretApp) Draw(s *Surface) error {
	return a.editor.Draw(s, Rect{X: 2, Y: 1, Width: 8, Height: 1}, true, DuskTheme())
}

func TestEditorCaretOnTestScreen(t *testing.T) {
	editor := testEditor(t, "海Z", 16)
	edit(t, editor, Event{Kind: Key, Code: Left})
	s, err := NewTestScreen(caretApp{editor}, 12, 3, Options{})
	check(t, err)
	defer s.Close()
	if _, _, ok, err := s.TextCursor(); ok || err != nil {
		t.Fatal(ok, err)
	}
	wantStep(t, s, 0, true, true)
	x, y, ok, err := s.TextCursor()
	check(t, err)
	if !ok || x != 4 || y != 1 {
		t.Fatal(x, y, ok)
	}
	c, ok, err := s.CellAt(x, y)
	check(t, err)
	if !ok || c.Text() != "Z" || c.Style.Attrs&Reverse == 0 {
		t.Fatal(c, ok)
	}
	wantStep(t, s, 0, false, false)
	check(t, s.Close())
	if _, _, _, err := s.TextCursor(); err != ErrClosed {
		t.Fatal(err)
	}
	if _, _, err := s.CellAt(0, 0); err != ErrClosed {
		t.Fatal(err)
	}
}

func TestANSILinePolicies(t *testing.T) {
	s := surface(t)
	base := Style{FG: 0x123456, BG: 0x112233, Attrs: Italic}
	const src = "\x1b[1;7;38;2;1;2;3;48;5;196mX\x1b[0mY"
	for mode, want := range map[ANSIColors]Style{
		ANSIAll:        {FG: 0x010203, BG: 0xff0000, Attrs: Italic | Bold | Reverse},
		ANSIForeground: {FG: 0x010203, BG: base.BG, Attrs: Italic | Bold},
		ANSIPlain:      base,
	} {
		n, err := s.ANSILine(0, int(mode), 10, src, ANSIOptions{Style: base, Colors: mode})
		check(t, err)
		if n != 2 {
			t.Fatal(n)
		}
		for x, style := range []Style{want, base} {
			c, ok, err := s.CellAt(x, int(mode))
			check(t, err)
			if !ok || c.Style != style {
				t.Fatalf("mode %d col %d got %+v, want %+v", mode, x, c.Style, style)
			}
		}
	}
}

func TestANSILineClippingAndControls(t *testing.T) {
	s := surface(t)
	const src = "\x1b]8;;https://example.test\x07海\x1b]8;;\x1b\\\t\x1b[2Je\u0301\x00\xff\x1b]52;c;hidden\a界\nnext"
	w, err := ANSIWidth(src, 0)
	check(t, err)
	if w != 8 {
		t.Fatal(w)
	}
	check(t, s.Fill(0, 0, 40, 1, '#', Style{}))
	n, err := s.ANSILine(1, 0, 6, src, ANSIOptions{Scroll: 1})
	check(t, err)
	if n != 6 {
		t.Fatal(n)
	}
	snap, err := s.Snapshot()
	check(t, err)
	if !strings.HasPrefix(snap, "#   e\u0301� #") {
		t.Fatalf("%q", snap)
	}
	out := frame(t, s)
	for _, bad := range []string{"example.test", "hidden", "\x1b]", "next"} {
		if bytes.Contains(out, []byte(bad)) {
			t.Fatalf("leaked %q into %q", bad, out)
		}
	}
	for stop, want := range map[int]int{0: 5, 1: 3, 4: 5, 8: 9, 255: 256} {
		w, err := ANSIWidth("a\tb", stop)
		check(t, err)
		if w != want {
			t.Fatal(stop, w)
		}
	}
	if n, err := s.ANSILine(39, 1, 20, "海", ANSIOptions{}); n != 1 || err != nil {
		t.Fatal(n, err)
	}
	if n, err := s.ANSILine(0, 1, 20, "", ANSIOptions{}); n != 0 || err != nil {
		t.Fatal(n, err)
	}
}

func TestANSIValidation(t *testing.T) {
	s := surface(t)
	frame(t, s)
	for _, o := range []ANSIOptions{
		{Colors: 3}, {Style: Style{Attrs: 64}}, {Style: Style{BG: 1 << 24}},
		{TabStop: -1}, {TabStop: 256}, {Scroll: -1},
	} {
		if _, err := s.ANSILine(0, 0, 2, "x", o); err != ErrRange {
			t.Fatal(o, err)
		}
	}
	for _, tab := range []int{-1, 256} {
		if _, err := ANSIWidth("x", tab); err != ErrRange {
			t.Fatal(tab, err)
		}
	}
	if _, err := s.ANSILine(0, 0, -1, "x", ANSIOptions{}); err != ErrRange {
		t.Fatal(err)
	}
	big := strings.Repeat("x", MaxText+1)
	if _, err := ANSIWidth(big, 0); err != ErrRange {
		t.Fatal(err)
	}
	if _, err := s.ANSILine(0, 0, 2, big, ANSIOptions{}); err != ErrRange {
		t.Fatal(err)
	}
	if len(frame(t, s)) != 0 {
		t.Fatal("invalid arguments changed the grid")
	}
	check(t, s.Close())
	if _, err := s.ANSILine(0, 0, 2, "x", ANSIOptions{}); err != ErrClosed {
		t.Fatal(err)
	}
}

func BenchmarkCellInspection(b *testing.B) {
	s, err := New(40, 1)
	if err != nil {
		b.Fatal(err)
	}
	defer s.Close()
	if _, err := s.Text(0, 0, "👩🏻‍❤️‍💋‍👨🏾", Style{}); err != nil {
		b.Fatal(err)
	}
	if err := s.SetTextCursor(2, 0); err != nil {
		b.Fatal(err)
	}
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		c, ok, err := s.CellAt(0, 0)
		if err != nil || !ok || c.Width != 2 {
			b.Fatal(c, ok, err)
		}
		if x, _, ok, err := s.TextCursor(); err != nil || !ok || x != 2 {
			b.Fatal(x, ok, err)
		}
	}
}

func BenchmarkANSILine(b *testing.B) {
	s, err := New(40, 1)
	if err != nil {
		b.Fatal(err)
	}
	defer s.Close()
	const line = "\x1b[1;32mPASS\x1b[0m\t海"
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		w, err := ANSIWidth(line, 0)
		if err != nil {
			b.Fatal(err)
		}
		if n, err := s.ANSILine(0, 0, 40, line, ANSIOptions{}); err != nil || n != w {
			b.Fatal(n, err)
		}
	}
}
