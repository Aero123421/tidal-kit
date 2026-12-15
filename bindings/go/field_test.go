//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

import (
	"math"
	"strings"
	"sync"
	"testing"
)

func testField(t *testing.T, text string, limit int) *Field {
	t.Helper()
	f, err := NewField(text, limit)
	check(t, err)
	t.Cleanup(func() { _ = f.Close() })
	return f
}

func fieldEvent(t *testing.T, f *Field, e Event, want FieldKind) {
	t.Helper()
	got, err := f.Handle(e)
	if err != nil || got != want {
		t.Fatalf("field event %+v returned %v %v, want %v", e, got, err, want)
	}
}

func TestFieldAtomicRejection(t *testing.T) {
	for _, limit := range []int{0, MaxFieldBytes + 1} {
		if _, err := NewField("", limit); err != ErrRange {
			t.Fatal(limit, err)
		}
	}
	const initial = "海e\u0301"
	f := testField(t, initial, 8)
	fieldEvent(t, f, Event{Kind: Key, Code: Left, Mods: Shift}, FieldMoved)
	want := FieldState{Cursor: 3, SelectionStart: 3, SelectionEnd: 6}
	if s, err := f.State(); err != nil || s != want {
		t.Fatal(s, err)
	}
	for _, bad := range []string{"a\tb", "\n", "\r", "\x00", "\x1b", "\u202e", "\xff", strings.Repeat("x", MaxFieldBytes+1)} {
		if _, err := NewField(bad, MaxFieldBytes); err != ErrRange {
			t.Fatal(err)
		}
		if err := f.Set(bad); err != ErrRange {
			t.Fatal(err)
		}
		fieldEvent(t, f, Event{Kind: Key, Code: Enter}, FieldRejected)
		fieldEvent(t, f, Event{Kind: Key, Code: Escape}, FieldCancelled)
		if s, err := f.State(); err != nil || s != want {
			t.Fatal(s, err)
		}
		if k, err := f.Insert(bad); err != nil || k != FieldRejected {
			t.Fatal(k, err)
		}
		want.Rejected = true
		if s, err := f.State(); err != nil || s != want {
			t.Fatal(s, err)
		}
		want.Rejected = false
		if got, err := f.Text(); err != nil || got != initial {
			t.Fatal(got, err)
		}
		fieldEvent(t, f, Event{Kind: Key, Code: Escape}, FieldCancelled)
	}
	if k, err := f.Insert(""); err != nil || k != FieldIgnored {
		t.Fatal(k, err)
	}
	if k, err := f.Insert("xy"); err != nil || k != FieldEdited {
		t.Fatal(k, err)
	}
	owned, err := f.Text()
	check(t, err)
	if err := f.Set("too large"); err != ErrRange {
		t.Fatal(err)
	}
	fieldEvent(t, f, Event{Kind: Key, Code: Left}, FieldMoved)
	fieldEvent(t, f, Event{Kind: Key, Code: Enter}, FieldRejected)
	check(t, f.Set("eight123"))
	fieldEvent(t, f, Event{Kind: Key, Rune: '!'}, FieldRejected)
	fieldEvent(t, f, Event{Kind: Key, Code: Backspace}, FieldEdited)
	fieldEvent(t, f, Event{Kind: Key, Code: Enter}, FieldSubmitted)
	if got, err := f.Text(); err != nil || got != "eight12" || owned != "海xy" {
		t.Fatal(got, owned, err)
	}
}

func TestFieldSelectBytes(t *testing.T) {
	const text = "海e\u0301x"
	f := testField(t, text, 16)
	check(t, f.SelectBytes(4, 3)) // Backwards, starting inside the accented glyph.
	want := FieldState{Cursor: 3, SelectionStart: 3, SelectionEnd: 6}
	selected, err := f.SelectedText()
	check(t, err)
	if selected != "e\u0301" {
		t.Fatal(selected)
	}
	for _, pair := range [][2]int{{1, 3}, {3, 5}, {-1, 0}, {0, len(text) + 1}, {math.MaxInt, 3}} {
		if err := f.SelectBytes(pair[0], pair[1]); err != ErrRange {
			t.Fatal(pair, err)
		}
		if s, err := f.State(); err != nil || s != want {
			t.Fatal(pair, s, err)
		}
	}
	check(t, f.SelectBytes(4, 4))
	if s, err := f.State(); err != nil || s != (FieldState{Cursor: 3, SelectionStart: 3, SelectionEnd: 3}) {
		t.Fatal(s, err)
	}
	if got, err := f.SelectedText(); err != nil || got != "" {
		t.Fatal(got, err)
	}
	fieldEvent(t, f, Event{Kind: PasteBegin}, FieldIgnored)
	fieldEvent(t, f, Event{Kind: PasteByte, Byte: 'X'}, FieldIgnored)
	check(t, f.SelectBytes(0, 3))
	fieldEvent(t, f, Event{Kind: PasteEnd}, FieldRejected)
	check(t, f.SelectBytes(4, 6))
	fieldEvent(t, f, Event{Kind: Key, Code: Enter}, FieldRejected)
	if kind, err := f.Insert("!"); err != nil || kind != FieldEdited {
		t.Fatal(kind, err)
	}
	if got, err := f.Text(); err != nil || got != "海!x" || selected != "e\u0301" {
		t.Fatal(got, selected, err)
	}
}

func TestFieldWordKeys(t *testing.T) {
	f := testField(t, "東京　大阪", 15)
	var p Parser
	feed := func(wire string, want FieldKind) {
		t.Helper()
		count := 0
		for _, b := range []byte(wire) {
			p.Feed([]byte{b}, func(e Event) {
				fieldEvent(t, f, e, want)
				count++
			})
		}
		if count != 1 {
			t.Fatalf("decoded %d events for %q", count, wire)
		}
	}
	feed("!", FieldRejected)
	feed("\x1b[1;6D", FieldMoved) // Ctrl+Shift+Left selects 大阪.
	if s, err := f.State(); err != nil || s != (FieldState{9, 9, 15, true}) {
		t.Fatal(s, err)
	}
	feed("\r", FieldRejected)
	feed("\x1b[3;3~", FieldEdited) // Alt+Delete removes the selection.
	feed("\r", FieldSubmitted)
	if got, err := f.Text(); err != nil || got != "東京　" {
		t.Fatal(got, err)
	}
	feed("\x1b[127;5u", FieldEdited) // CSI-u Ctrl+Backspace skips the space.
	if got, err := f.Text(); err != nil || got != "" {
		t.Fatal(got, err)
	}
}

func TestFieldPasteAndFocus(t *testing.T) {
	f := testField(t, "x", 5)
	s := surface(t)
	paste := func(text string) {
		t.Helper()
		fieldEvent(t, f, Event{Kind: PasteBegin}, FieldIgnored)
		for _, b := range []byte(text) {
			fieldEvent(t, f, Event{Kind: PasteByte, Byte: b}, FieldIgnored)
		}
	}
	for _, bad := range []string{"\xff", "a\nb", "12345", "123456"} {
		paste(bad)
		fieldEvent(t, f, Event{Kind: PasteEnd}, FieldRejected)
		fieldEvent(t, f, Event{Kind: Key, Code: Enter}, FieldRejected)
	}
	paste("abc")
	check(t, f.Draw(s, s.Area(), "", false, DefaultTheme()))
	fieldEvent(t, f, Event{Kind: PasteEnd}, FieldRejected)
	paste("海!")
	if text, err := f.Text(); err != nil || text != "x" {
		t.Fatal(text, err)
	}
	fieldEvent(t, f, Event{Kind: PasteEnd}, FieldEdited)
	if text, err := f.Text(); err != nil || text != "x海!" {
		t.Fatal(text, err)
	}
	fieldEvent(t, f, Event{Kind: Key, Code: Enter}, FieldSubmitted)
	fieldEvent(t, f, Event{Kind: Key, Code: Tab}, FieldIgnored)
	fieldEvent(t, f, Event{Kind: Key, Code: Down}, FieldIgnored)
}

func TestFieldDrawAndDrag(t *testing.T) {
	f := testField(t, "a海b", 32)
	s := surface(t)
	area := Rect{X: 3, Y: 2, Width: 10, Height: 3}
	draw := func() { t.Helper(); check(t, f.Draw(s, area, "Filter", true, DuskTheme())) }
	draw()
	if x, y, ok, err := s.TextCursor(); err != nil || !ok || x != 7 || y != 2 {
		t.Fatal(x, y, ok, err)
	}
	fieldEvent(t, f, Event{Kind: Mouse, X: 4, Y: 2, Button: MouseLeft}, FieldMoved)
	fieldEvent(t, f, Event{Kind: Mouse, X: 6, Y: 2, Button: MouseLeft, Action: Move}, FieldMoved)
	fieldEvent(t, f, Event{Kind: Mouse, X: 6, Y: 2, Button: MouseNone, Action: Release}, FieldMoved)
	if st, err := f.State(); err != nil || st != (FieldState{Cursor: 4, SelectionStart: 1, SelectionEnd: 4}) {
		t.Fatal(st, err)
	}
	draw()
	if x, _, _, err := s.TextCursor(); err != nil || x != 6 {
		t.Fatal(x, err)
	}
	fieldEvent(t, f, Event{Kind: Key, Rune: 'x'}, FieldEdited)
	if value, err := f.Text(); err != nil || value != "axb" {
		t.Fatal(value, err)
	}
	check(t, f.Set(""))
	draw()
	if c, ok, err := s.CellAt(5, 2); err != nil || !ok || c.Text() != "F" || c.Style.FG != DuskTheme().Muted {
		t.Fatal(c, ok, err)
	}
	if _, err := f.Handle(Event{Kind: Mouse, X: -1}); err != ErrRange {
		t.Fatal(err)
	}
	if err := f.Draw(s, area, "\xff", true, DuskTheme()); err != ErrRange {
		t.Fatal(err)
	}
	check(t, s.Close())
	if err := f.Draw(s, area, "", true, DuskTheme()); err != ErrClosed {
		t.Fatal(err)
	}
}

func TestFieldAliasesAndClose(t *testing.T) {
	f := testField(t, "abc", 32)
	alias := *f
	s := surface(t)
	var wg, ready sync.WaitGroup
	for i := 0; i < 4; i++ {
		ready.Add(1)
		wg.Add(1)
		go func() {
			defer wg.Done()
			if value, err := alias.Text(); err != nil || value != "abc" {
				t.Errorf("shared text %q, %v", value, err)
			}
			ready.Done()
			for j := 0; j < 100; j++ {
				_, _ = alias.Text()
				_, _ = alias.Revision()
				_, _, _ = alias.Submission()
				_ = alias.CancelPaste()
				_ = alias.SelectBytes(0, 1)
				_, _ = alias.SelectedText()
				_, _ = alias.State()
				_, _ = alias.Handle(Event{Kind: Key, Code: Left})
				_ = alias.Draw(s, s.Area(), "", true, DefaultTheme())
			}
		}()
	}
	ready.Wait()
	check(t, f.Close())
	wg.Wait()
	for _, closed := range []*Field{nil, {}, &alias} {
		if revision, err := closed.Revision(); err != ErrFieldClosed || revision != 0 {
			t.Fatal(revision, err)
		}
	}
	if _, ok, err := alias.Submission(); ok || err != ErrFieldClosed {
		t.Fatal(ok, err)
	}
	if err := alias.CancelPaste(); err != ErrFieldClosed {
		t.Fatal(err)
	}
	if _, err := alias.Text(); err != ErrFieldClosed {
		t.Fatal(err)
	}
	if err := alias.SelectBytes(0, 0); err != ErrFieldClosed {
		t.Fatal(err)
	}
	if _, err := alias.SelectedText(); err != ErrFieldClosed {
		t.Fatal(err)
	}
	if _, err := alias.Insert("x"); err != ErrFieldClosed {
		t.Fatal(err)
	}
	if err := alias.Draw(s, s.Area(), "", true, DuskTheme()); err != ErrFieldClosed {
		t.Fatal(err)
	}
	if _, err := (*Field)(nil).State(); err != ErrFieldClosed {
		t.Fatal(err)
	}
	check(t, alias.Close())
}

func BenchmarkFieldDraw(b *testing.B) {
	f, err := NewField("日本語", MaxQueryBytes)
	if err != nil {
		b.Fatal(err)
	}
	defer f.Close()
	s, err := New(60, 1)
	if err != nil {
		b.Fatal(err)
	}
	defer s.Close()
	area := s.Area()
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		if err := f.Draw(s, area, "Search", true, DefaultTheme()); err != nil {
			b.Fatal(err)
		}
	}
}

func TestFieldSubmission(t *testing.T) {
	f := testField(t, "", 8)
	want := func(text string, ready bool) {
		t.Helper()
		got, ok, err := f.Submission()
		if err != nil || ok != ready || got != text {
			t.Fatalf("submission = %q %v %v, want %q %v", got, ok, err, text, ready)
		}
	}
	check(t, f.CancelPaste())
	want("", true)
	check(t, f.Set("本番"))
	check(t, f.SelectBytes(6, 3))
	fieldEvent(t, f, Event{Kind: PasteBegin}, FieldIgnored)
	fieldEvent(t, f, Event{Kind: PasteByte, Byte: 'A'}, FieldIgnored)
	want("", false)
	if state, err := f.State(); err != nil || state != (FieldState{3, 3, 6, false}) {
		t.Fatal(state, err)
	}
	fieldEvent(t, f, Event{Kind: PasteEnd}, FieldEdited)
	want("本A", true)

	// A Save action cannot submit the old text after a lost paste target.
	check(t, f.SelectBytes(0, 3))
	fieldEvent(t, f, Event{Kind: PasteBegin}, FieldIgnored)
	fieldEvent(t, f, Event{Kind: PasteByte, Byte: 'B'}, FieldIgnored)
	check(t, f.CancelPaste())
	check(t, f.CancelPaste())
	want("", false)
	if state, err := f.State(); err != nil || state != (FieldState{3, 0, 3, true}) {
		t.Fatal(state, err)
	}
	fieldEvent(t, f, Event{Kind: Key, Code: Enter}, FieldRejected)
	fieldEvent(t, f, Event{Kind: Key, Code: Escape}, FieldCancelled)
	want("本A", true)
	if err := f.Set("too long!"); err != ErrRange {
		t.Fatal(err)
	}
	want("", false)
	check(t, f.Set("12345678"))
	want("12345678", true)
}

func TestEditorsPersianNonJoiner(t *testing.T) {
	const word = "می\u200cخواهم"
	for _, wire := range []string{word, "\x1b[200~" + word + "\x1b[201~"} {
		f := testField(t, "", len(word))
		a := testEditor(t, "", len(word))
		var p Parser
		p.Feed([]byte(wire), func(e Event) {
			_, err := f.Handle(e)
			check(t, err)
			edit(t, a, e)
		})
		if got, ok, err := f.Submission(); err != nil || !ok || got != word {
			t.Fatalf("field received %q via %q, submit=%v err=%v", got, wire, ok, err)
		}
		wantText(t, a, word)
		// Selecting only U+200C expands to the preceding Arabic letter.
		check(t, a.SelectBytes(len("می"), len("می\u200c")))
		if got, err := a.SelectedText(); err != nil || got != "ی\u200c" {
			t.Fatal(got, err)
		}
	}
}

func TestFieldRevisionForDelayedValidation(t *testing.T) {
	f := testField(t, "cat", 3)
	revision := func() uint64 {
		t.Helper()
		r, err := f.Revision()
		check(t, err)
		return r
	}
	// Capture and compare only on the UI goroutine. Simulate a worker
	// returning the token for a previously accepted value.
	original := revision()
	accept := func(token uint64) bool {
		t.Helper()
		if token != revision() {
			return false
		}
		_, ok, err := f.Submission()
		check(t, err)
		return ok
	}
	fieldEvent(t, f, Event{Kind: Key, Code: Left}, FieldMoved)
	check(t, f.SelectBytes(0, 1))
	if !accept(original) {
		t.Fatal("navigation invalidated result")
	}

	// A pending paste and a rejected edit block even a matching token.
	fieldEvent(t, f, Event{Kind: PasteBegin}, FieldIgnored)
	fieldEvent(t, f, Event{Kind: PasteByte, Byte: 'b'}, FieldIgnored)
	if revision() != original || accept(original) {
		t.Fatal("pending paste")
	}
	check(t, f.CancelPaste())
	if revision() != original || accept(original) {
		t.Fatal("rejected paste")
	}
	fieldEvent(t, f, Event{Kind: Key, Code: Escape}, FieldCancelled)
	if !accept(original) {
		t.Fatal("recovery changed the text revision")
	}
	if err := f.Set("oversized"); err != ErrRange {
		t.Fatal(err)
	}
	if revision() != original || accept(original) {
		t.Fatal("rejected replacement")
	}

	// Equal byte lengths and even returning to the original string must
	// never revive an old validation result.
	check(t, f.SelectBytes(0, 1))
	fieldEvent(t, f, Event{Kind: Key, Rune: 'b'}, FieldEdited)
	replacement := revision()
	if accept(original) || !accept(replacement) {
		t.Fatal("cat to bat")
	}
	check(t, f.SelectBytes(0, 1))
	if kind, err := f.Insert("c"); err != nil || kind != FieldEdited {
		t.Fatal(kind, err)
	}
	if got, ok, err := f.Submission(); err != nil || !ok || got != "cat" {
		t.Fatal(got, ok, err)
	}
	if accept(original) || accept(replacement) {
		t.Fatal("revived an earlier result")
	}
	restored := revision()
	check(t, f.Set("cat"))
	if accept(restored) || !accept(revision()) {
		t.Fatal("Set must invalidate the prior result")
	}
}

func TestFieldGraphemeEditing(t *testing.T) {
	f := testField(t, "", 128)
	for _, cluster := range []string{"क्षि", "का", "a\u0301\u0302\u0303\u0304\u0305"} {
		check(t, f.Set("A"))
		for _, r := range cluster {
			fieldEvent(t, f, Event{Kind: Key, Rune: r}, FieldEdited)
		}
		fieldEvent(t, f, Event{Kind: Key, Code: Left, Mods: Shift}, FieldMoved)
		if got, err := f.SelectedText(); err != nil || got != cluster {
			t.Fatalf("Shift+Left selected %q, want %q (%v)", got, cluster, err)
		}
		fieldEvent(t, f, Event{Kind: Key, Code: Right}, FieldMoved)
		fieldEvent(t, f, Event{Kind: Key, Code: Backspace}, FieldEdited)
		if got, err := f.Text(); err != nil || got != "A" {
			t.Fatalf("Backspace left %q after %q (%v)", got, cluster, err)
		}
	}
	check(t, f.Set("Aक्षिB"))
	inside := len("Aक")
	check(t, f.SelectBytes(inside, inside))
	if st, err := f.State(); err != nil || st.Cursor != 1 {
		t.Fatal(st, err)
	}
	fieldEvent(t, f, Event{Kind: Key, Code: Delete}, FieldEdited)
	if got, err := f.Text(); err != nil || got != "AB" {
		t.Fatal(got, err)
	}
}

func TestStyledEditors(t *testing.T) {
	s := surface(t)
	area := Rect{X: 2, Y: 1, Width: 16, Height: 2}
	cell := func(x, y int) Cell {
		t.Helper()
		c, ok, err := s.CellAt(x, y)
		if err != nil || !ok {
			t.Fatal(x, y, err)
		}
		return c
	}
	for _, preset := range []Preset{PresetHarbor, PresetPaper, PresetHighContrastDark} {
		theme, err := ThemePreset(preset)
		check(t, err)
		sys := DesignSystem{Styles: map[DesignPart]StylePatch{PartField: {Add: Underline}}}
		if preset != PresetHarbor {
			sys.Theme = &theme
		}
		check(t, s.Resize(24, 6))
		if preset == PresetPaper {
			check(t, s.Resize(80, 24))
		}
		f, a := testField(t, "", 64), testEditor(t, "東京\nB", 64)
		check(t, f.DrawStyled(s, area, "Search", 0, sys))
		if c := cell(2, 1); c.Text() != "S" || c.Style.FG != theme.Muted || c.Style.Attrs&Underline == 0 {
			t.Fatal(c)
		}
		check(t, f.Set("東京"))
		check(t, f.SelectBytes(0, 6))
		check(t, a.SelectBytes(0, 6))
		for _, multi := range []bool{false, true} {
			check(t, s.SetMode(RGB))
			check(t, s.Clear(0))
			if multi {
				check(t, a.Draw(s, area, true, theme))
			} else {
				check(t, f.Draw(s, area, "", true, theme))
			}
			sample := func() [4]Cell { return [4]Cell{cell(2, 1), cell(4, 1), cell(6, 1), cell(2, 2)} }
			want := sample()
			for i := range want {
				if multi || i < 3 {
					want[i].Style.Attrs |= Underline
				}
			}
			draw := func(state DesignState) error {
				if multi {
					return a.DrawStyled(s, area, state, sys)
				}
				return f.DrawStyled(s, area, "", state, sys)
			}
			check(t, s.Clear(0))
			check(t, draw(StateFocused))
			if got := sample(); got != want {
				t.Fatalf("preset %v multiline %t: got %v want %v", preset, multi, got, want)
			}
			if err := draw(StateSelected); err != ErrRange {
				t.Fatal(err)
			}
			if x, y, ok, err := s.TextCursor(); err != nil || !ok || x != 6 || y != 1 {
				t.Fatal(x, y, ok, err)
			}
			check(t, s.SetMode(Mono))
			check(t, s.Clear(0))
			check(t, draw(StateFocused|StateDisabled))
			if _, _, ok, err := s.TextCursor(); err != nil || ok {
				t.Fatal(ok, err)
			}
			inactive := cell(2, 1)
			attr := Dim
			if preset == PresetHighContrastDark {
				attr = Italic
			}
			if inactive.Style.Attrs&attr == 0 || inactive.Style.Attrs&Underline == 0 {
				t.Fatal(inactive)
			}
			check(t, draw(StateDisabled))
			if cell(2, 1) != inactive {
				t.Fatal(cell(2, 1))
			}
		}
		for _, read := range []func() (string, error){f.SelectedText, a.SelectedText} {
			if text, err := read(); err != nil || text != "東京" {
				t.Fatal(text, err)
			}
		}
	}
}

func TestStyledEditorErrors(t *testing.T) {
	s := surface(t)
	f, a := testField(t, "", 32), testEditor(t, "", 32)
	sys := DesignSystem{}
	if err := f.DrawStyled(s, s.Area(), "\xff", 0, sys); err != ErrRange {
		t.Fatal(err)
	}
	if err := a.DrawStyled(s, Rect{MaxAxis, 0, 1, 1}, 0, sys); err != ErrRange {
		t.Fatal(err)
	}
	check(t, f.Close())
	check(t, a.Close())
	if err := f.DrawStyled(s, s.Area(), "", 0, sys); err != ErrFieldClosed {
		t.Fatal(err)
	}
	if err := a.DrawStyled(s, s.Area(), 0, sys); err != ErrTextAreaClosed {
		t.Fatal(err)
	}
}
