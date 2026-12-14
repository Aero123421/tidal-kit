//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

import (
	"bytes"
	"fmt"
	"math"
	"strings"
	"sync"
	"testing"
)

func testEditor(t *testing.T, text string, limit int) *TextArea {
	t.Helper()
	a, err := NewTextArea(text, limit)
	check(t, err)
	t.Cleanup(func() { _ = a.Close() })
	return a
}

func edit(t *testing.T, a *TextArea, event Event) EditKind {
	t.Helper()
	kind, err := a.Handle(event)
	check(t, err)
	return kind
}

func wantText(t *testing.T, a *TextArea, want string) {
	t.Helper()
	got, err := a.Text()
	check(t, err)
	if got != want {
		t.Fatalf("text = %q, want %q", got, want)
	}
}

func ExampleTextArea_SelectBytes() {
	const draft = "Boiling point: 373 K"
	editor, err := NewTextArea(draft, 128)
	if err != nil {
		panic(err)
	}
	defer editor.Close()

	start, end, found, err := Find(draft, "373 k")
	if err != nil {
		panic(err)
	}
	if found {
		if err := editor.SelectBytes(start, end); err != nil {
			panic(err)
		}
		match, err := editor.SelectedText()
		if err != nil {
			panic(err)
		}
		fmt.Println(match)
	}
	// Output: 373 K
}

func TestTextAreaSelectSearchResult(t *testing.T) {
	const draft = "line\r\nKe\u0301海"
	a := testEditor(t, draft, 64)
	start, end, found, err := Find(draft, "ke")
	if err != nil || !found || start != 6 || end != 10 {
		t.Fatal(start, end, found, err)
	}
	check(t, a.SelectBytes(end, start)) // Include the accent and put the caret first.
	before := TextAreaState{Row: 1, Column: 0, LineCount: 2, SelectionStart: 6, SelectionEnd: 12}
	for _, pair := range [][2]int{{7, 10}, {6, 13}, {0, -1}, {len(draft) + 1, 0}, {0, math.MaxInt}} {
		if err := a.SelectBytes(pair[0], pair[1]); err != ErrRange {
			t.Fatal(pair, err)
		}
		if s, err := a.State(); err != nil || s != before {
			t.Fatal(pair, s, err)
		}
	}
	match, err := a.SelectedText()
	check(t, err)
	check(t, a.Insert("!"))
	wantText(t, a, "line\r\n!海")
	if match != "Ke\u0301" {
		t.Fatal(match)
	}
	edit(t, a, Event{Kind: Key, Rune: 'z', Mods: Ctrl})
	wantText(t, a, draft)
	if s, err := a.State(); err != nil || s != before {
		t.Fatal(s, err)
	}
}

func TestTextAreaWrapHeight(t *testing.T) {
	a := testEditor(t, "", 64)
	if mode, err := a.Wrap(); err != nil || mode != WrapNone {
		t.Fatal(mode, err)
	}
	for _, tc := range []struct {
		text             string
		mode             Wrap
		width, cap, want int
	}{
		{"", WrapWord, 1, 1, 1},
		{"abcdef", WrapNone, 3, 4, 1},
		{"abcdef", WrapGlyph, 3, math.MaxUint32, 3}, // Last row holds the caret.
		{"abcdef", WrapGlyph, 3, 2, 2},
		{"abcdef", WrapGlyph, 0, 2, 0},
		{"abcdef", WrapWord, 3, 0, 0},
		{"abcdef", WrapWord, MaxAxis, 5, 1},
		{"A海B", WrapWord, 3, 5, 2},
	} {
		check(t, a.SetWrap(tc.mode))
		check(t, a.Set(tc.text))
		if mode, err := a.Wrap(); err != nil || mode != tc.mode {
			t.Fatal(tc, mode, err)
		}
		if n, err := a.HeightForWidth(tc.width, tc.cap); err != nil || n != tc.want {
			t.Fatal(tc, n, err)
		}
	}
	if err := a.SetWrap(Wrap(4)); err != ErrRange {
		t.Fatal(err)
	}
	for _, dims := range [][2]int{{-1, 1}, {MaxAxis + 1, 0}, {1, -1}, {1, math.MaxUint32 + 1}} {
		if _, err := a.HeightForWidth(dims[0], dims[1]); err != ErrRange {
			t.Fatal(dims, err)
		}
	}
}

func TestTextAreaProse(t *testing.T) {
	const text = "海辺。明日"
	a := testEditor(t, "", 64)
	check(t, a.SetWrap(WrapProse))
	check(t, a.Set(text))
	if mode, err := a.Wrap(); err != nil || mode != WrapProse {
		t.Fatal(mode, err)
	}
	if n, err := a.HeightForWidth(4, 10); err != nil || n != 4 {
		t.Fatal(n, err)
	}
	s := surface(t)
	check(t, s.Resize(4, 4))
	check(t, a.Draw(s, s.Area(), true, DefaultTheme()))
	if got, err := s.Snapshot(); err != nil || got != "海  \n辺。\n明日\n    " {
		t.Fatal(got, err)
	}
	if x, y, ok, err := s.TextCursor(); err != nil || !ok || x != 0 || y != 3 {
		t.Fatal(x, y, ok, err)
	}
	wantText(t, a, text)
}

func TestTextAreaWrapNavigation(t *testing.T) {
	a := testEditor(t, "abc defg", 64)
	s := surface(t)
	revision, err := a.Revision()
	check(t, err)
	for _, tc := range []struct {
		mode  Wrap
		start int
	}{{WrapWord, 4}, {WrapGlyph, 6}, {WrapProse, 4}} {
		check(t, a.SetWrap(tc.mode))
		check(t, a.MoveTo(0, 0, false))
		check(t, a.Draw(s, Rect{0, 0, 6, 2}, true, DefaultTheme()))
		// Measuring another width must not change the presented layout.
		if n, err := a.HeightForWidth(20, 5); err != nil || n != 1 {
			t.Fatal(n, err)
		}
		edit(t, a, Event{Kind: Key, Code: Down})
		want := TextAreaState{Row: 0, Column: tc.start, LineCount: 1, SelectionStart: tc.start, SelectionEnd: tc.start}
		if got, err := a.State(); err != nil || got != want {
			t.Fatal(tc, got, err)
		}
		check(t, a.Draw(s, Rect{0, 0, 8, 3}, true, DefaultTheme()))
		check(t, a.SetWrap(WrapNone))
		if got, err := a.State(); err != nil || got != want {
			t.Fatal(tc, got, err)
		}
	}
	if got, err := a.Revision(); err != nil || got != revision {
		t.Fatal(got, err)
	}
	wantText(t, a, "abc defg")
}

func TestTextAreaMoveTo(t *testing.T) {
	a := testEditor(t, "a\t海z\r\nend!", 64)
	want := func(row, column int, text string) {
		t.Helper()
		if s, err := a.State(); err != nil || s.Row != row || s.Column != column {
			t.Fatal(s, err)
		}
		if got, err := a.SelectedText(); err != nil || got != text {
			t.Fatalf("selection = %q, %v, want %q", got, err, text)
		}
	}
	check(t, a.SelectBytes(7, 7))
	want(0, 7, "")
	check(t, a.SelectBytes(6, 7))
	want(1, 0, "\r\n")
	check(t, a.SelectBytes(8, 7))
	want(0, 7, "\r\n")

	edit(t, a, Event{Kind: PasteBegin})
	edit(t, a, Event{Kind: PasteByte, Byte: 'X'})
	check(t, a.MoveTo(0, 5, false)) // Inside 海.
	if edit(t, a, Event{Kind: PasteEnd}) != EditRejected {
		t.Fatal("accepted interrupted paste")
	}
	want(0, 4, "")
	check(t, a.MoveTo(math.MaxInt, 2, true))
	want(1, 2, "海z\r\nen")
	check(t, a.MoveTo(0, 3, true)) // Inside the tab, across the original anchor.
	want(0, 1, "\t")
	if a.MoveTo(-1, 0, false) != ErrRange || a.MoveTo(0, -1, true) != ErrRange {
		t.Fatal("accepted negative coordinates")
	}
	want(0, 1, "\t")
	if huge := uint64(math.MaxUint32) + 1; huge <= math.MaxInt {
		// Narrowing this value directly to uint32 would put the caret at (0, 0).
		check(t, a.MoveTo(int(huge), int(huge), false))
		want(1, 4, "")
		if err := a.SelectBytes(0, int(huge)); err != ErrRange {
			t.Fatal(err)
		}
		want(1, 4, "")
	}
	check(t, a.MoveTo(math.MaxInt, math.MaxInt, false))
	want(1, 4, "")
}

func TestTextAreaSelectionAndHistory(t *testing.T) {
	const initial = "A\r\n海e\u0301"
	a := testEditor(t, initial, 32)
	if edit(t, a, Event{Kind: Key, Code: Left, Mods: Shift}) != EditMoved {
		t.Fatal("expected selection change")
	}
	state, err := a.State()
	check(t, err)
	if state != (TextAreaState{Row: 1, Column: 2, LineCount: 2, SelectionStart: 6, SelectionEnd: 9}) {
		t.Fatalf("selection = %+v", state)
	}
	check(t, a.Insert("!"))
	wantText(t, a, "A\r\n海!")
	ctrl := func(r rune) EditKind {
		return edit(t, a, Event{Kind: Key, Rune: r, Mods: Ctrl})
	}
	if ctrl('z') != EditEdited {
		t.Fatal("expected undo")
	}
	wantText(t, a, initial)
	ctrl('y')
	wantText(t, a, "A\r\n海!")
	ctrl('a')
	ctrl('x')
	wantText(t, a, "")
	ctrl('v')
	wantText(t, a, "A\r\n海!")
	check(t, a.Set("new"))
	ctrl('z')
	wantText(t, a, "new")
	edit(t, a, Event{Kind: Key, Code: Enter})
	wantText(t, a, "new\n")
}

func TestTextAreaLimits(t *testing.T) {
	for _, tc := range []struct {
		text  string
		limit int
	}{{"", -1}, {"", 0}, {"", MaxText + 1}, {"海", 2}, {"\r", 1}, {"\x00", 1}, {"\xff", 1}} {
		if a, err := NewTextArea(tc.text, tc.limit); err != ErrRange {
			_ = a.Close()
			t.Fatalf("NewTextArea(%q, %d) error = %v", tc.text, tc.limit, err)
		}
	}
	full := strings.Repeat("a", MaxText)
	a := testEditor(t, full, MaxText)
	wantText(t, a, full)
	if a.Insert("x") != ErrRange || a.Set(full+"x") != ErrRange || a.Set("\x1b") != ErrRange {
		t.Fatal("accepted invalid write")
	}
	wantText(t, a, full)
	check(t, a.Set(""))
	wantText(t, a, "")
	b := testEditor(t, "x", 1)
	if edit(t, b, Event{Kind: Key, Rune: 'y'}) != EditRejected {
		t.Fatal("accepted oversized edit")
	}
	wantText(t, b, "x")
	if _, err := b.Handle(Event{Kind: Mouse, X: -1}); err != ErrRange {
		t.Fatal(err)
	}
}

func TestTextAreaPaste(t *testing.T) {
	a := testEditor(t, "", 8)
	paste := func(text string) EditKind {
		edit(t, a, Event{Kind: PasteBegin})
		for _, b := range []byte(text) {
			edit(t, a, Event{Kind: PasteByte, Byte: b})
		}
		return edit(t, a, Event{Kind: PasteEnd})
	}
	if paste("海\r\t") != EditEdited {
		t.Fatal("expected paste")
	}
	wantText(t, a, "海\n\t")
	for _, bad := range []string{"abcd", "a\xff", "\x13"} {
		if paste(bad) != EditRejected {
			t.Fatalf("accepted paste %q", bad)
		}
		wantText(t, a, "海\n\t")
	}
	edit(t, a, Event{Kind: Key, Rune: 'z', Mods: Ctrl})
	wantText(t, a, "")
	edit(t, a, Event{Kind: PasteBegin})
	edit(t, a, Event{Kind: PasteByte, Byte: 'X'})
	edit(t, a, Event{Kind: Focus, Focused: false})
	edit(t, a, Event{Kind: PasteEnd})
	wantText(t, a, "")
}

func TestTextAreaCompletePaste(t *testing.T) {
	const initial = "東京　大阪"
	a := testEditor(t, initial, 20)
	edit(t, a, Event{Kind: Key, Code: Left, Mods: Ctrl | Shift})
	before, err := a.State()
	check(t, err)
	if before.SelectionStart != 9 || before.SelectionEnd != 15 || before.Column != 6 {
		t.Fatalf("word selection = %+v", before)
	}
	for _, tc := range []struct {
		data      []byte
		truncated bool
		want      EditKind
	}{
		{nil, false, EditIgnored},
		{nil, true, EditRejected},
		{[]byte("prefix"), true, EditRejected},
		{[]byte("a\xff"), false, EditRejected},
		{[]byte("a\r\x00"), false, EditRejected},
		{[]byte("123456789012"), false, EditRejected}, // Fits alone, exceeds limit after replacement.
		{bytes.Repeat([]byte("x"), MaxText+1), false, EditRejected},
	} {
		got, err := a.Paste(tc.data, tc.truncated)
		if err != nil || got != tc.want {
			t.Fatalf("paste(%d bytes, %t) = %v, %v, want %v", len(tc.data), tc.truncated, got, err, tc.want)
		}
		wantText(t, a, initial)
		if s, err := a.State(); err != nil || s != before {
			t.Fatal(s, err)
		}
	}

	const input = "海\r\nx\r\r\n\t"
	const after = "東京　海\r\nx\n\r\n\t"
	data := []byte(input)
	if k, err := a.Paste(data, false); err != nil || k != EditEdited || string(data) != input {
		t.Fatal(k, err, data)
	}
	data[0] = 'x'
	wantText(t, a, after)
	edit(t, a, Event{Kind: Key, Rune: 'z', Mods: Ctrl})
	wantText(t, a, initial)
	if s, err := a.State(); err != nil || s != before {
		t.Fatalf("undo selection = %+v, %v", s, err)
	}
	edit(t, a, Event{Kind: Key, Rune: 'y', Mods: Ctrl})
	wantText(t, a, after)
	edit(t, a, Event{Kind: Key, Code: Backspace, Mods: Alt})
	wantText(t, a, "東京　海\r\n")
}

func TestTextAreaPasteEndsUnfinishedStream(t *testing.T) {
	a := testEditor(t, "", 8)
	for _, truncated := range []bool{true, false} {
		edit(t, a, Event{Kind: PasteBegin})
		edit(t, a, Event{Kind: PasteByte, Byte: 'X'})
		_, err := a.Paste([]byte("海\r"), truncated)
		check(t, err)
		if edit(t, a, Event{Kind: PasteEnd}) != EditRejected {
			t.Fatal("accepted the end of a displaced stream")
		}
	}
	wantText(t, a, "海\n")
}

func TestTextAreaMouseAndResize(t *testing.T) {
	a := testEditor(t, "abc\ndef", 32)
	s := surface(t)
	theme := DefaultTheme()
	check(t, a.Draw(s, Rect{2, 1, 8, 3}, true, theme))
	edit(t, a, Event{Kind: Mouse, X: 3, Y: 1, Button: MouseLeft, Action: Press})
	edit(t, a, Event{Kind: Mouse, X: 5, Y: 1, Button: MouseLeft, Action: Move})
	edit(t, a, Event{Kind: Mouse, X: 5, Y: 1, Button: MouseLeft, Action: Release})
	check(t, a.Insert("X"))
	wantText(t, a, "aX\ndef")
	check(t, s.Resize(1, 1))
	check(t, a.Draw(s, s.Area(), true, theme))
	check(t, s.Resize(10, 3))
	check(t, a.Draw(s, s.Area(), false, theme))
	grid, err := s.Snapshot()
	check(t, err)
	if !strings.Contains(grid, "aX") || !strings.Contains(grid, "def") {
		t.Fatalf("resized grid = %q", grid)
	}
	check(t, s.Close())
	if err := a.Draw(s, Rect{}, true, theme); err != ErrClosed {
		t.Fatal(err)
	}
}

func TestTextAreaSharedLifetime(t *testing.T) {
	a := testEditor(t, "abc", 64)
	s := surface(t)
	alias := *a
	var wg sync.WaitGroup
	for i := 0; i < 8; i++ {
		wg.Add(1)
		go func(copy TextArea) {
			defer wg.Done()
			for n := 0; n < 50; n++ {
				_ = copy.SelectBytes(0, 2)
				_ = copy.MoveTo(0, 1, true)
				_, _ = copy.SelectedText()
				_ = copy.CancelPaste()
				_, _, _ = copy.Submission()
				_, _ = copy.AcknowledgeRejection()
				_, err := copy.Text()
				if err != nil && err != ErrTextAreaClosed {
					t.Error(err)
				}
				if err := copy.Draw(s, s.Area(), true, DefaultTheme()); err != nil && err != ErrTextAreaClosed {
					t.Error(err)
				}
			}
			_ = copy.Close()
		}(alias)
	}
	wg.Wait()
	for _, closed := range []*TextArea{a, &alias, nil, {}} {
		check(t, closed.Close())
		if err := closed.SetWrap(WrapWord); err != ErrTextAreaClosed {
			t.Fatal(err)
		}
		if _, err := closed.Wrap(); err != ErrTextAreaClosed {
			t.Fatal(err)
		}
		if _, err := closed.HeightForWidth(1, 1); err != ErrTextAreaClosed {
			t.Fatal(err)
		}
		if _, err := closed.Revision(); err != ErrTextAreaClosed {
			t.Fatal(err)
		}
		if _, err := closed.Modified(); err != ErrTextAreaClosed {
			t.Fatal(err)
		}
		if err := closed.MarkSaved(1); err != ErrTextAreaClosed {
			t.Fatal(err)
		}
		if _, _, err := closed.TextWithRevision(); err != ErrTextAreaClosed {
			t.Fatal(err)
		}
		if _, err := closed.Find("a", SearchOptions{}); err != ErrTextAreaClosed {
			t.Fatal(err)
		}
		if _, err := closed.State(); err != ErrTextAreaClosed {
			t.Fatal(err)
		}
		if err := closed.SelectBytes(0, 0); err != ErrTextAreaClosed {
			t.Fatal(err)
		}
		if err := closed.MoveTo(0, 0, false); err != ErrTextAreaClosed {
			t.Fatal(err)
		}
		if _, err := closed.SelectedText(); err != ErrTextAreaClosed {
			t.Fatal(err)
		}
		if _, ok, err := closed.Submission(); ok || err != ErrTextAreaClosed {
			t.Fatal(ok, err)
		}
		if state, err := closed.SubmissionState(); state != SubmitInvalid || err != ErrTextAreaClosed {
			t.Fatal(state, err)
		}
		if changed, err := closed.AcknowledgeRejection(); changed || err != ErrTextAreaClosed {
			t.Fatal(changed, err)
		}
		if err := closed.CancelPaste(); err != ErrTextAreaClosed {
			t.Fatal(err)
		}
		if _, err := closed.Paste(nil, false); err != ErrTextAreaClosed {
			t.Fatal(err)
		}
	}
}

func TestTextAreaSaveCheckpoint(t *testing.T) {
	a := testEditor(t, "start", 64)
	current := func(modified bool) uint64 {
		t.Helper()
		if dirty, err := a.Modified(); err != nil || dirty != modified {
			t.Fatal(dirty, err)
		}
		rev, err := a.Revision()
		check(t, err)
		if rev == 0 {
			t.Fatal("missing revision")
		}
		return rev
	}
	initial := current(false)
	check(t, a.Insert("\r\n海"))
	text, saving, err := a.TextWithRevision()
	check(t, err)
	if saving == initial || current(true) != saving {
		t.Fatal(initial, saving)
	}
	// A worker writes the snapshot while editing continues.
	check(t, a.Insert("!"))
	latest := current(true)
	check(t, a.MarkSaved(saving))
	if text != "start\r\n海" || saving == latest || current(true) != latest {
		t.Fatal(text, saving, latest)
	}
	edit(t, a, Event{Kind: Key, Rune: 'z', Mods: Ctrl})
	wantText(t, a, text)
	if current(false) != saving {
		t.Fatal("undo missed saved revision")
	}
	edit(t, a, Event{Kind: Key, Rune: 'y', Mods: Ctrl})
	if current(true) != latest {
		t.Fatal("redo changed revision")
	}
	check(t, a.MarkSaved(latest))
	if a.Set("\xff") != ErrRange || current(false) != latest {
		t.Fatal("failed Set changed document")
	}

	// Loading even the same text starts a new document.
	check(t, a.Set(text))
	fresh := current(false)
	for _, old := range []uint64{0, initial, saving, latest, math.MaxUint64} {
		if a.MarkSaved(old) != ErrRange || current(false) != fresh {
			t.Fatal(old, fresh)
		}
	}
	check(t, a.Insert("?"))
	if a.MarkSaved(latest) != ErrRange || current(true) == latest {
		t.Fatal("stale save accepted")
	}
}

func TestTextAreaAtomicSnapshot(t *testing.T) {
	a := testEditor(t, "a", 16)
	first, err := a.Revision()
	check(t, err)
	check(t, a.Insert("b"))
	second, err := a.Revision()
	check(t, err)
	alias := *a
	var wg sync.WaitGroup
	wg.Add(1)
	go func() {
		defer wg.Done()
		for i := 0; i < 256; i++ {
			text, rev, err := alias.TextWithRevision()
			if err != nil || !(text == "a" && rev == first || text == "ab" && rev == second) {
				t.Errorf("inconsistent snapshot %q %d %v", text, rev, err)
				return
			}
		}
	}()
	for i := 0; i < 128; i++ {
		edit(t, a, Event{Kind: Key, Rune: 'z', Mods: Ctrl})
		edit(t, a, Event{Kind: Key, Rune: 'y', Mods: Ctrl})
	}
	wg.Wait()
}

func TestTextAreaFind(t *testing.T) {
	const draft = "Ke\u0301\r\nke! Ke"
	a := testEditor(t, draft, 128)
	rev, err := a.Revision()
	check(t, err)
	hit := func(q string, opts SearchOptions, start, end, row, col int) {
		t.Helper()
		if ok, err := a.Find(q, opts); !ok || err != nil {
			t.Fatal(q, opts, ok, err)
		}
		if s, err := a.State(); err != nil || s != (TextAreaState{row, col, 2, start, end}) {
			t.Fatal(q, s, err)
		}
		if text, err := a.SelectedText(); err != nil || text != draft[start:end] {
			t.Fatal(q, text, err)
		}
	}
	miss := func(q string, opts SearchOptions, want error) {
		t.Helper()
		before, err := a.State()
		check(t, err)
		if ok, err := a.Find(q, opts); ok || err != want {
			t.Fatal(q, opts, ok, err)
		}
		if s, err := a.State(); err != nil || s != before {
			t.Fatal(s, err)
		}
	}
	miss("ke", SearchOptions{NoWrap: true}, nil)
	hit("ke", SearchOptions{}, 8, 10, 1, 2)
	fold := SearchOptions{IgnoreCase: true}
	hit("ke", fold, 12, 16, 1, 6)
	hit("ke", fold, 0, 6, 0, 2) // Include the combining accent.
	miss("ke", SearchOptions{IgnoreCase: true, Backward: true, NoWrap: true}, nil)
	back := SearchOptions{IgnoreCase: true, Backward: true}
	hit("ke", back, 12, 16, 1, 4)
	hit("ke", back, 8, 10, 1, 0)
	hit("\n", back, 6, 8, 0, 2)
	hit("\r", SearchOptions{}, 6, 8, 1, 0)
	miss("", fold, nil)
	miss("missing", fold, nil)
	miss("\xff", fold, ErrRange)
	miss(strings.Repeat("x", MaxQueryBytes+1), fold, ErrRange)
	if current, err := a.Revision(); err != nil || current != rev {
		t.Fatal(rev, current, err)
	}
	check(t, a.Insert(" "))
	wantText(t, a, "Ke\u0301 ke! Ke")
	edit(t, a, Event{Kind: Key, Rune: 'z', Mods: Ctrl})
	wantText(t, a, draft)
	if dirty, err := a.Modified(); err != nil || dirty {
		t.Fatal(dirty, err)
	}
}

func TestTextAreaFindPaste(t *testing.T) {
	query := strings.Repeat("a", MaxQueryBytes)
	a := testEditor(t, query, MaxQueryBytes+1)
	edit(t, a, Event{Kind: PasteBegin})
	edit(t, a, Event{Kind: PasteByte, Byte: 'x'})
	if ok, err := a.Find(query, SearchOptions{}); err != nil || !ok {
		t.Fatal(ok, err)
	}
	if kind := edit(t, a, Event{Kind: PasteEnd}); kind != EditRejected {
		t.Fatal(kind)
	}
	wantText(t, a, query)
}

func TestTextAreaCancelPaste(t *testing.T) {
	a := testEditor(t, "海", 32)
	check(t, a.Insert("a"))
	check(t, a.SelectBytes(3, 0))
	before, err := a.State()
	check(t, err)
	rev, err := a.Revision()
	check(t, err)
	edit(t, a, Event{Kind: PasteBegin})
	edit(t, a, Event{Kind: PasteByte, Byte: 'B'})
	check(t, a.CancelPaste())
	check(t, a.CancelPaste())
	if state, err := a.State(); err != nil || state != before {
		t.Fatal(state, err)
	}
	if text, current, err := a.TextWithRevision(); err != nil || current != rev || text != "海a" {
		t.Fatal(text, current, err)
	}
	edit(t, a, Event{Kind: Key, Mods: Ctrl, Rune: 'z'})
	wantText(t, a, "海")
	edit(t, a, Event{Kind: PasteBegin})
	edit(t, a, Event{Kind: PasteByte, Byte: 'x'})
	if kind := edit(t, a, Event{Kind: PasteEnd}); kind != EditEdited {
		t.Fatal(kind)
	}
	wantText(t, a, "海x")
}

func TestTextAreaGraphemeEditing(t *testing.T) {
	a := testEditor(t, "", 128)
	for _, cluster := range []string{"क्षि", "का", "a\u0301\u0302\u0303\u0304\u0305", "\r\n"} {
		check(t, a.Set("A"))
		if kind, err := a.Paste([]byte(cluster), false); kind != EditEdited || err != nil {
			t.Fatal(kind, err)
		}
		edit(t, a, Event{Kind: Key, Code: Backspace})
		wantText(t, a, "A")
		edit(t, a, Event{Kind: Key, Mods: Ctrl, Rune: 'z'})
		wantText(t, a, "A"+cluster)
		edit(t, a, Event{Kind: Key, Code: Left, Mods: Shift})
		if got, err := a.SelectedText(); err != nil || got != cluster {
			t.Fatalf("Shift+Left selected %q, want %q (%v)", got, cluster, err)
		}
	}
	check(t, a.Set("Aक्षिB"))
	if found, err := a.Find("ष", SearchOptions{}); err != nil || !found {
		t.Fatal(found, err)
	}
	if got, err := a.SelectedText(); err != nil || got != "क्षि" {
		t.Fatal(got, err)
	}
	// The editor can paint multiple columns for a single editing unit.
	columns, err := Width("क्षि")
	check(t, err)
	for i := 0; i <= columns; i++ {
		check(t, a.MoveTo(0, 1+i, false))
		want := 1
		if i == columns {
			want += len("क्षि")
		}
		if state, err := a.State(); err != nil || state.SelectionStart != want || state.SelectionEnd != want {
			t.Fatal(i, state, err)
		}
	}
}

func TestTextAreaSubmissionBeforeDraw(t *testing.T) {
	a := testEditor(t, "", 6)
	alias := *a
	want := func(state SubmissionState, text string) {
		t.Helper()
		if got, err := alias.SubmissionState(); err != nil || got != state {
			t.Fatal(got, err)
		}
		if ready, err := alias.CanSubmit(); err != nil || ready != (state == SubmitReady) {
			t.Fatal(ready, err)
		}
		if got, ok, err := alias.Submission(); err != nil || ok != (state == SubmitReady) || got != text {
			t.Fatal(got, ok, err)
		}
	}
	keep := func(want bool) {
		t.Helper()
		if changed, err := a.AcknowledgeRejection(); err != nil || changed != want {
			t.Fatal(changed, err)
		}
	}
	want(SubmitReady, "")
	keep(false)
	check(t, a.Insert("海\r\n"))
	rev, err := a.Revision()
	check(t, err)
	if err := a.Insert("xx"); err != ErrRange {
		t.Fatal(err)
	}
	want(SubmitReady, "海\r\n")
	edit(t, a, Event{Kind: PasteBegin})
	edit(t, a, Event{Kind: PasteByte, Byte: 'x'})
	keep(false)
	want(SubmitPendingPaste, "")
	check(t, a.CancelPaste())
	want(SubmitRejected, "")
	wantText(t, a, "海\r\n")
	keep(true)
	keep(false)
	if current, err := a.Revision(); err != nil || current != rev {
		t.Fatal(current, err)
	}
	if modified, err := a.Modified(); err != nil || !modified {
		t.Fatal(modified, err)
	}
	want(SubmitReady, "海\r\n")
	if kind, err := a.Paste([]byte("xx"), false); err != nil || kind != EditRejected {
		t.Fatal(kind, err)
	}
	check(t, a.MarkSaved(rev))
	check(t, a.Insert(""))
	if kind, err := a.Paste(nil, false); err != nil || kind != EditIgnored {
		t.Fatal(kind, err)
	}
	want(SubmitRejected, "")
	check(t, a.Insert("!"))
	want(SubmitReady, "海\r\n!")
	if kind, err := a.Paste(nil, true); err != nil || kind != EditRejected {
		t.Fatal(kind, err)
	}
	check(t, a.Set(""))
	want(SubmitReady, "")
}
