//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

import (
	"math"
	"reflect"
	"strings"
	"testing"
)

func TestHintBarKeepGap(t *testing.T) {
	s := surface(t)
	check(t, s.Resize(5, 1))
	items := []Hint{{Key: "A"}, {Key: "B"}, {Key: "Q", Priority: 1}}
	soft, err := MeasureHintBar(5, 1, items, HintBarOptions{})
	check(t, err)
	if soft.Shown != 3 || soft.Gap != 1 {
		t.Fatal(soft)
	}
	key := Style{FG: 0x458df0}
	for _, gap := range []int{0, 3} {
		opts := HintBarOptions{KeepGap: true, Gap: gap, Key: &key}
		measured, err := MeasureHintBar(5, 1, items, opts)
		check(t, err)
		layout, err := s.HintBar(s.Area(), items, opts)
		check(t, err)
		want := gap
		if want == 0 {
			want = 2
		}
		if !reflect.DeepEqual(layout, measured) || layout.Shown != 2 || layout.Gap != want || layout.Slots[1].Bounds.Width != 0 {
			t.Fatal(gap, layout, measured)
		}
		if _, ok := layout.Hit(want, 0); ok {
			t.Fatal("gap received hit")
		}
		i, hit := layout.Hit(want+1, 0)
		cell, ok, err := s.CellAt(want+1, 0)
		check(t, err)
		if !hit || i != 2 || !ok || cell.Style != key {
			t.Fatal(i, hit, cell, ok)
		}
	}
}

func TestHintBarReservedSpace(t *testing.T) {
	items := []Hint{{Key: "P", Label: "Play"}, {Key: "Q"}}
	options := HintBarOptions{Reserve: []int{7}}
	for _, label := range []string{"Play", "Pause"} {
		items[0].Label = label
		l, err := MeasureHintBar(12, 1, items, options)
		check(t, err)
		_, active := l.Hit(6, 0)
		if l.Slots[1].Key.X != 9 || active != (label == "Pause") {
			t.Fatalf("%s overran its label or moved Quit: %+v", label, l)
		}
	}
	items[0].Label = "Play"
	narrow, err := MeasureHintBar(8, 1, items, options)
	check(t, err)
	if narrow.Slots[1].Key.X != 7 {
		t.Fatal("reservation hid Quit", narrow)
	}
	for _, bad := range [][]int{{-1}, {MaxAxis + 1}, {0, 0, 0}} {
		if _, err := MeasureHintBar(20, 1, items, HintBarOptions{Reserve: bad}); err != ErrRange {
			t.Fatal(bad, err)
		}
	}
}

func TestDesignStyle(t *testing.T) {
	for preset, want := range []Theme{DefaultTheme(), DuskTheme(), HighContrastDark(), HighContrastLight()} {
		theme, err := ThemePreset(Preset(preset))
		check(t, err)
		if theme != want {
			t.Fatal(preset, theme, want)
		}
	}
	for _, preset := range []Preset{PresetPaper, PresetHarbor} {
		theme, err := ThemePreset(preset)
		check(t, err)
		for role := RoleText; role <= RoleProgress; role++ {
			disabled, err := theme.DesignStyle(role, StateDisabled)
			check(t, err)
			combined, err := theme.DesignStyle(role, StateHovered|StateSelected|StateFocused|StatePressed|StateDisabled)
			check(t, err)
			if disabled != combined || disabled.FG != theme.Muted {
				t.Fatal(preset, role, disabled, combined)
			}
		}
		theme.Accent = 0x123456
		key, err := theme.DesignStyle(RoleKeycap, 0)
		check(t, err)
		if key != (Style{FG: theme.Accent, BG: theme.Selected, Attrs: Bold}) {
			t.Fatal(key)
		}
		pressed, err := theme.DesignStyle(RoleKeycap, StateFocused|StatePressed)
		check(t, err)
		if pressed.Attrs&Underline == 0 {
			t.Fatal(pressed)
		}
	}
	if _, err := ThemePreset(PresetHarbor + 1); err != ErrRange {
		t.Fatal(err)
	}
	if _, err := DefaultTheme().DesignStyle(RoleProgress+1, 0); err != ErrRange {
		t.Fatal(err)
	}
	if _, err := DefaultTheme().DesignStyle(RoleText, 32); err != ErrRange {
		t.Fatal(err)
	}
	if _, err := (Theme{Edge: 1 << 24}).DesignStyle(RoleText, 0); err != ErrRange {
		t.Fatal(err)
	}
}

func TestHintBarWrappingAndHits(t *testing.T) {
	bare := ""
	items := []Hint{{Key: "e\u0301", Label: "保存"}, {Key: "界", Label: "戻る", Compact: &bare, Priority: 9}}
	opts := HintBarOptions{Wrap: true, Alignment: AlignRight, Disabled: []int{0}}
	l, err := MeasureHintBar(6, 2, items, opts)
	check(t, err)
	if l.Shown != 2 || l.Frame.Height != 2 || len(l.Slots) != 2 {
		t.Fatal(l)
	}
	first, second := l.Slots[0], l.Slots[1]
	if first.Key.Width != 1 || first.Label.Width != 4 || !first.Disabled || second.Key != (Rect{4, 1, 2, 1}) || !second.Compact || second.Label.Width != 0 {
		t.Fatal(l)
	}
	for _, x := range []int{-1, 0, 1, 2, 3, 4, 5, 6, math.MaxInt} {
		for _, y := range []int{-1, 0, 1, 2, math.MaxInt} {
			i, ok := l.Hit(x, y)
			if ok != (y == 1 && (x == 4 || x == 5)) || ok && i != 1 {
				t.Fatal(x, y, i, ok)
			}
		}
	}
	narrow, err := MeasureHintBar(2, 1, items, opts)
	check(t, err)
	if narrow.Shown != 1 || narrow.Slots[0].Bounds.Width != 0 || !narrow.Slots[1].Compact {
		t.Fatal(narrow)
	}
	if i, ok := narrow.Hit(0, 0); !ok || i != 1 {
		t.Fatal(i, ok)
	}
	for _, v := range []HintVariant{HintFloating, HintToolbar} {
		l, err := MeasureHintBar(20, 1, items, HintBarOptions{Variant: v})
		check(t, err)
		if l.Variant != HintKeycaps {
			t.Fatal(l)
		}
	}
}

func TestHintBarDrawing(t *testing.T) {
	s := surface(t)
	check(t, s.Resize(46, 7))
	canvas, err := s.View(Rect{1, 1, 44, 5})
	check(t, err)
	area := Rect{2, 1, 80, 8}
	items := testHints()
	theme, err := ThemePreset(PresetHarbor)
	check(t, err)
	held := 1
	for v := HintMinimal; v <= HintToolbar; v++ {
		opts := HintBarOptions{Variant: v, Theme: &theme, Alignment: AlignCenter}
		measured, err := MeasureHintBar(42, 4, items, opts)
		check(t, err)
		if measured.Variant != v || measured.Shown != len(items) {
			t.Fatal(measured)
		}
		opts.Pressed = &held
		for _, mode := range []Mode{RGB, Indexed, Mono} {
			check(t, s.SetMode(mode))
			check(t, s.Fill(0, 0, 46, 7, '#', Style{}))
			got, err := canvas.HintBar(area, items, opts)
			check(t, err)
			if !reflect.DeepEqual(got, measured) {
				t.Fatal(mode, got, measured)
			}
			key := got.Slots[held].Key
			cell, ok, err := canvas.CellAt(area.X+key.X, area.Y+key.Y)
			check(t, err)
			if !ok || cell.Style.Attrs&Underline == 0 {
				t.Fatal(v, mode, cell)
			}
			snap, err := s.Snapshot()
			check(t, err)
			for y, row := range strings.Split(snap, "\n") {
				if y < 2 || y >= 2+got.Frame.Height {
					if row != strings.Repeat("#", 46) {
						t.Fatalf("row %d: %q", y, row)
					}
				} else if !strings.HasPrefix(row, "###") || !strings.HasSuffix(row, "#") || strings.Count(row, "#") != 4 {
					t.Fatal(row)
				}
			}
		}
	}
	check(t, s.Resize(10, 1))
	if _, err := canvas.HintBar(area, items, HintBarOptions{}); err != ErrClosed {
		t.Fatal(err)
	}
	check(t, s.Close())
	if _, err := s.HintBar(area, items, HintBarOptions{}); err != ErrClosed {
		t.Fatal(err)
	}
}

func TestHintBarSeparatorAndStyles(t *testing.T) {
	s := surface(t)
	check(t, s.Resize(32, 1))
	zero := 0
	sep := "界"
	key, label, surface, divider := Style{FG: 1}, Style{FG: 2}, Style{FG: 3}, Style{FG: 4}
	opts := HintBarOptions{Variant: HintSegmented, Padding: &zero, Separator: &sep, Key: &key, Label: &label, Surface: &surface, Divider: &divider}
	items := testHints()[:2]
	l, err := s.HintBar(s.Area(), items, opts)
	check(t, err)
	p := l.Slots[1]
	if l.Padding != 0 || p.Cap != p.Key || p.Separator.Width != 2 {
		t.Fatal(l)
	}
	if _, ok := l.Hit(p.Separator.X, p.Separator.Y); ok {
		t.Fatal(l)
	}
	for x, want := range map[int]Style{p.Key.X: key, p.Label.X: label, p.Separator.X: divider, 31: surface} {
		cell, ok, err := s.CellAt(x, 0)
		check(t, err)
		if !ok || cell.Style != want {
			t.Fatal(x, cell, want)
		}
	}
	sep = ""
	l, err = MeasureHintBar(32, 1, items, opts)
	check(t, err)
	if l.Slots[1].Separator.Width != 0 {
		t.Fatal(l)
	}
	opts.Separator = nil
	l, err = MeasureHintBar(32, 1, items, opts)
	check(t, err)
	if l.Slots[1].Separator.Width == 0 {
		t.Fatal(l)
	}
}

func TestHintBarLimits(t *testing.T) {
	items := make([]Hint, MaxHints)
	for i := range items {
		items[i].Key = "A"
	}
	layout, err := MeasureHintBar(MaxAxis, MaxAxis, items, HintBarOptions{Disabled: []int{0, 31, 32, 63}})
	check(t, err)
	if layout.Shown != MaxHints {
		t.Fatal(layout.Shown)
	}
	for i, p := range layout.Slots {
		if p.Disabled != (i == 0 || i == 31 || i == 32 || i == 63) {
			t.Fatal(i, p)
		}
	}
	empty, separator := "", "·"
	opts := HintBarOptions{Separator: &separator}
	for _, size := range []int{255, 256, 257, MaxText, MaxText + 1} {
		large := []Hint{{Key: "A", Label: strings.Repeat("x", size-1-len(separator)), Compact: &empty}}
		l, err := MeasureHintBar(1, 1, large, opts)
		if size > MaxText {
			if err != ErrRange {
				t.Fatal(err)
			}
		} else if err != nil || l.Shown != 1 || !l.Slots[0].Compact {
			t.Fatal(size, l, err)
		}
	}
	for _, dim := range []int{-1, MaxAxis + 1, math.MaxInt} {
		if _, err := MeasureHintBar(dim, 1, nil, opts); err != ErrRange {
			t.Fatal(err)
		}
		if _, err := MeasureHintBar(1, dim, nil, opts); err != ErrRange {
			t.Fatal(err)
		}
	}
	s := surface(t)
	frame(t, s)
	negative, past, large := -1, 1, MaxAxis+1
	invalid := "\xff"
	for _, o := range []HintBarOptions{
		{Gap: -1}, {Gap: large}, {Padding: &negative}, {Padding: &large}, {Alignment: AlignRight + 1}, {Variant: HintToolbar + 1},
		{Primary: &negative}, {Trailing: &past},
		{Hovered: &negative}, {Selected: &past}, {Focused: &negative}, {Pressed: &past}, {Disabled: []int{-1}}, {Disabled: []int{1}},
		{Theme: &Theme{Accent: 1 << 24}}, {Key: &Style{Attrs: 64}}, {Label: &Style{FG: 1 << 24}},
		{Surface: &Style{BG: 1 << 24}}, {Divider: &Style{Attrs: 64}}, {Separator: &invalid},
	} {
		if _, err := s.HintBar(s.Area(), items[:1], o); err != ErrRange {
			t.Fatal(o, err)
		}
	}
	for _, bad := range [][]Hint{make([]Hint, MaxHints+1), {{Key: "X", Priority: 256}}, {{Key: "X", Compact: &invalid}}, {{Key: invalid}}} {
		if _, err := s.HintBar(s.Area(), bad, opts); err != ErrRange {
			t.Fatal(len(bad), err)
		}
	}
	if _, err := s.HintBar(Rect{Y: -1}, items, opts); err != ErrRange {
		t.Fatal(err)
	}
	if len(frame(t, s)) != 0 {
		t.Fatal("invalid input changed grid")
	}
}

func TestHintBarStateStyles(t *testing.T) {
	s := surface(t)
	check(t, s.Resize(48, 1))
	theme, err := ThemePreset(PresetPaper)
	check(t, err)
	hovered, selected, focused, pressed := 0, 1, 2, 3
	opts := HintBarOptions{
		Variant: HintKeycaps, Theme: &theme, Hovered: &hovered, Selected: &selected,
		Focused: &focused, Pressed: &pressed, Disabled: []int{4},
	}
	items := []Hint{{Key: "A"}, {Key: "B"}, {Key: "C"}, {Key: "D"}, {Key: "E"}}
	l, err := s.HintBar(s.Area(), items, opts)
	check(t, err)
	for i, state := range []DesignState{StateHovered, StateSelected, StateFocused, StatePressed, StateDisabled} {
		want, err := theme.DesignStyle(RoleKeycap, state)
		check(t, err)
		if state == StateHovered {
			// Hover connects the key to the caption with a shared surface.
			want = Style{FG: theme.FG, BG: theme.Selected, Attrs: Bold | Underline}
		}
		key := l.Slots[i].Key
		cell, ok, err := s.CellAt(key.X, key.Y)
		check(t, err)
		if !ok || cell.Style != want {
			t.Fatal(i, cell, want)
		}
	}
}

func TestHintBarPrimaryAndTrailing(t *testing.T) {
	s := surface(t)
	check(t, s.Resize(36, 1))
	items := []Hint{{Key: "A", Label: "Add"}, {Key: "S", Label: "Save"}, {Key: "Q", Label: "Quit"}}
	save, quit, padding := 1, 2, 1
	base := Style{FG: 0x123456, BG: 0x456789, Attrs: Reverse}
	for _, variant := range []HintVariant{HintMinimal, HintSegmented} {
		opts := HintBarOptions{Variant: variant, Alignment: AlignCenter, Primary: &save, Trailing: &quit, Padding: &padding, Surface: &base}
		l, err := s.HintBar(s.Area(), items, opts)
		check(t, err)
		first, p, last := l.Slots[0], l.Slots[save], l.Slots[quit]
		if l.Background != base.FG || first.Bounds.X != 0 || last.Bounds.X+last.Bounds.Width != 36 || last.Separator.Width != 0 {
			t.Fatal(l)
		}
		if p.Cap != p.Key || p.Key.X != p.Bounds.X+1 || p.Label.X+p.Label.Width+1 != p.Bounds.X+p.Bounds.Width {
			t.Fatal(p)
		}
		for _, r := range []Rect{p.Key, p.Label} {
			cell, ok, err := s.CellAt(r.X, r.Y)
			check(t, err)
			if !ok || cell.Style.FG != DefaultTheme().Accent || cell.Style.Attrs&Bold == 0 {
				t.Fatal(variant, r, cell)
			}
		}
	}
}

func TestChordCaption(t *testing.T) {
	for chord, want := range map[Chord]string{
		{Code: Backspace, Mods: Ctrl | Alt | Shift}: "Ctrl+Alt+Shift+Backspace",
		{Rune: 's', Mods: Ctrl}:                     "Ctrl+s", {Rune: '海'}: "海", {Rune: ' '}: "Space",
		{Code: Up}: "↑", {Code: F12}: "F12", {Code: Tab}: "Tab", {Code: Escape}: "Esc",
	} {
		if got, err := chord.Caption(); err != nil || got != want {
			t.Fatalf("%+v: got %q, %v, want %q", chord, got, err, want)
		}
	}
	for _, chord := range []Chord{
		{}, {Code: F12 + 1}, {Code: Tab, Rune: 'x'}, {Rune: 'q', Mods: 8},
		{Rune: -1}, {Rune: 0xD800}, {Rune: 0x110000}, {Rune: '\x1b'}, {Rune: '\u200b'},
	} {
		if _, err := chord.Caption(); err != ErrRange {
			t.Fatal(chord, err)
		}
		if _, err := NewShortcuts([]Shortcut[int]{{Key: chord, Caption: "Override"}}); err != ErrRange {
			t.Fatal(chord, err)
		}
	}
}

func TestShortcutsScope(t *testing.T) {
	type command int
	const (
		save command = iota
		stage
		next
		closeDialog
	)
	compact := "保存"
	entries := []Shortcut[command]{
		{ID: save, Key: Chord{Code: Enter}, Caption: "改行", Label: "保存する", Compact: &compact, Priority: 10},
		{Reminder: true, Caption: "↑↓", Label: "Move"},
		{ID: stage, Key: Chord{Rune: 'Y'}, Label: "Stage", KeyboardOnly: true},
		{ID: next, Key: Chord{Rune: '海'}, Label: "Next"},
	}
	keys, err := NewShortcuts(entries)
	check(t, err)
	entries[0].ID = next
	compact = "changed"
	h := keys.Hints()
	*h[0].Compact = "changed again"
	h[0].Key = "not enter"
	h = keys.Hints()
	if h[0].Key != "改行" || *h[0].Compact != "保存" || h[0].Priority != 10 {
		t.Fatal(h)
	}
	s := surface(t)
	check(t, s.Resize(65, 2))
	bar, err := keys.Draw(s, Rect{Width: 65, Height: 1}, HintBarOptions{})
	check(t, err)
	if bar.Shown != 4 {
		t.Fatal(bar)
	}
	for i, slot := range bar.Slots {
		idx, hit := bar.Hit(slot.Bounds.X, slot.Bounds.Y)
		if !hit || idx != i {
			t.Fatal(i, slot)
		}
		id, ok := keys.ActionAt(idx)
		if ok != (i == 0 || i == 3) || ok && id != []command{save, 0, 0, next}[i] {
			t.Fatal(i, id, ok)
		}
	}
	for _, i := range []int{-1, 4} {
		if _, ok := keys.ActionAt(i); ok {
			t.Fatal(i)
		}
	}
	c, err := s.View(Rect{2, 1, 9, 1})
	check(t, err)
	bar, err = keys.Draw(c, c.Area(), HintBarOptions{})
	check(t, err)
	if bar.Shown != 1 || !bar.Slots[0].Compact {
		t.Fatal(bar)
	}
	var got []command
	var parser Parser
	parser.Feed([]byte("\rY海\x1b[200~Y\x1b[201~"), func(e Event) {
		if id, ok := keys.MatchUnhandled(e); ok {
			got = append(got, id)
		}
	})
	if !reflect.DeepEqual(got, []command{save, stage, next}) {
		t.Fatal(got)
	}
	for _, e := range []Event{
		{Kind: Key, Rune: 'y'}, {Kind: Key, Rune: 'Y', Mods: Shift}, {Kind: Key, Code: Enter, Mods: Ctrl},
		{Kind: Key, Code: Enter, Rune: 'x'}, {Kind: Key, Code: Down}, {Kind: Mouse, Code: Enter},
	} {
		if _, ok := keys.MatchUnhandled(e); ok {
			t.Fatal(e)
		}
	}
	dialog, err := NewShortcuts([]Shortcut[command]{{ID: closeDialog, Key: Chord{Code: Enter}}})
	check(t, err)
	if id, ok := dialog.MatchUnhandled(Event{Kind: Key, Code: Enter}); !ok || id != closeDialog {
		t.Fatal(id, ok)
	}
}

func TestShortcutsDisabled(t *testing.T) {
	s := surface(t)
	check(t, s.Resize(400, 1))
	entries := make([]Shortcut[int], MaxHints)
	for i := range entries {
		entries[i] = Shortcut[int]{Key: Chord{Rune: '海' + rune(i)}, ID: i, Disabled: i == 32 || i == 63}
	}
	keys, err := NewShortcuts(entries)
	check(t, err)
	disabled := keys.Disabled()
	disabled[0] = 0
	if !reflect.DeepEqual(keys.Disabled(), []int{32, 63}) {
		t.Fatal(keys.Disabled())
	}
	bar, err := keys.Draw(s, s.Area(), HintBarOptions{Disabled: []int{32}})
	check(t, err)
	for i, p := range bar.Slots {
		_, hit := bar.Hit(p.Bounds.X, p.Bounds.Y)
		_, mouse := keys.ActionAt(i)
		_, key := keys.MatchUnhandled(Event{Kind: Key, Rune: entries[i].Key.Rune})
		if p.Disabled != entries[i].Disabled || hit == p.Disabled || mouse != hit || key != hit {
			t.Fatal(i, p, hit, mouse, key)
		}
	}
	if _, err := keys.Draw(s, s.Area(), HintBarOptions{Disabled: disabled}); err != ErrRange {
		t.Fatal(err)
	}
	check(t, s.Close())
	if _, err := keys.Draw(s, Rect{}, HintBarOptions{}); err != ErrClosed {
		t.Fatal(err)
	}
}

func TestShortcutsRejectInvalid(t *testing.T) {
	key := Chord{Code: Enter}
	bad := "\xff"
	for i, entries := range [][]Shortcut[int]{
		nil, make([]Shortcut[int], MaxHints+1),
		{{Key: key, Disabled: true}, {Key: key, Caption: "Return"}},
		{{Key: key, Caption: "\u3000"}}, {{Key: key, Caption: "a\nb"}},
		{{Key: key, Priority: 256}}, {{Key: key, Label: bad}}, {{Key: key, Compact: &bad}},
		{{Key: key, Label: strings.Repeat("x", MaxText)}},
		{{Reminder: true}}, {{Reminder: true, Caption: "↑↓", ID: 1}}, {{Reminder: true, Caption: "↑↓", Key: key}},
	} {
		if table, err := NewShortcuts(entries); err != ErrRange || table != nil {
			t.Fatal(i, err)
		}
	}
}
