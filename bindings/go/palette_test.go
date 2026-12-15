//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

import (
	"strings"
	"testing"
)

type paletteApp struct {
	palette *CommandPalette
	last    CommandResult
	err     error
}

func (a *paletteApp) Draw(s *Surface) error {
	return a.palette.Draw(s, s.Area(), DefaultTheme())
}

func (a *paletteApp) Event(e Event) Action {
	a.last, a.err = a.palette.Handle(e)
	if a.err != nil || a.last.Kind == CommandChosen || a.last.Kind == CommandCancelled {
		return Quit
	}
	return Redraw
}

func TestPaletteApp(t *testing.T) {
	commands := []PaletteCommand{
		{Title: "Quit"},
		{Title: "Open", Aliases: []string{"load"}, Shortcut: "Ctrl+O"},
		{Title: "Deploy", Aliases: []string{"日本"}, DisabledReason: "Offline"},
	}
	p, err := NewCommandPalette(commands)
	check(t, err)
	defer p.Close()
	commands[2].Aliases[0] = "changed"
	commands[2].DisabledReason = ""
	a := &paletteApp{palette: p}
	s, err := NewTestScreen(a, 48, 7, Options{})
	check(t, err)
	defer s.Close()
	draw := func(want string) {
		t.Helper()
		_, drew, err := s.Step(0)
		check(t, err)
		snapshot, err := s.Snapshot()
		check(t, err)
		if !drew || !strings.Contains(snapshot, want) {
			t.Fatalf("missing %q in %q", want, snapshot)
		}
	}
	draw("Ctrl+O")
	check(t, s.Paste([]byte("日本")))
	draw("Offline")
	q, err := p.Query()
	check(t, err)
	n, err := p.Count()
	check(t, err)
	i, ok, err := p.Selected()
	check(t, err)
	if q != "日本" || n != 1 || !ok || i != 2 {
		t.Fatalf("query=%q matches=%d preview=%d,%t", q, n, i, ok)
	}
	check(t, s.Feed([]byte("\r")))
	if a.last != (CommandResult{CommandDisabled, 2}) || s.Finished() {
		t.Fatal(a.last, a.err)
	}
	check(t, p.Reset())
	check(t, s.Feed([]byte("LOAD")))
	check(t, s.Paste([]byte("\n")))
	check(t, s.Feed([]byte("\r")))
	if a.last != (CommandResult{Kind: CommandRejected}) || s.Finished() {
		t.Fatal(a.last, a.err)
	}
	check(t, s.Feed([]byte("\x7f\r")))
	if a.last != (CommandResult{CommandChosen, 1}) || !s.Finished() {
		t.Fatal(a.last, a.err)
	}
}

func TestPaletteValidation(t *testing.T) {
	buf, err := encodeCommands([]PaletteCommand{{Title: "Open", Shortcut: "Ctrl+O", Aliases: []string{"load"}}, {Title: "Quit"}})
	check(t, err)
	if string(buf) != "Open\x00Ctrl+O\x00\x00load\x00\x00Quit\x00\x00\x00\x00" {
		t.Fatalf("registry %q", buf)
	}
	limit := strings.Repeat("x", MaxText-4)
	_, err = encodeCommands([]PaletteCommand{{Title: limit}})
	check(t, err)
	commandsAtLimit := make([]PaletteCommand, 8192)
	for i := range commandsAtLimit {
		commandsAtLimit[i].Title = "a"
	}
	aliasesAtLimit := make([]string, 65536)
	for i := range aliasesAtLimit {
		aliasesAtLimit[i] = "b"
	}
	commandsAtLimit[0].Aliases = aliasesAtLimit
	_, err = encodeCommands(commandsAtLimit)
	check(t, err)
	for i, commands := range [][]PaletteCommand{
		{{}}, {{Title: "\xff"}}, {{Title: "a\x00b"}}, {{Title: "x", Shortcut: "\n"}},
		{{Title: "x", DisabledReason: "\x7f"}}, {{Title: "x", Aliases: []string{"\u0085"}}},
		{{Title: "x", Aliases: []string{""}}}, {{Title: limit + "x"}},
		append(commandsAtLimit, PaletteCommand{Title: "extra"}), {{Title: "x", Aliases: aliasesAtLimit}, {Title: "y", Aliases: []string{"extra"}}},
	} {
		if p, err := NewCommandPalette(commands); err != ErrRange {
			p.Close()
			t.Errorf("case %d: %v", i, err)
		}
	}
	p, err := NewCommandPalette(nil)
	check(t, err)
	defer p.Close()
	if _, ok, err := p.Selected(); ok || err != nil {
		t.Fatalf("empty palette %v %v", ok, err)
	}
	if result, err := p.Handle(Event{Kind: Key, Code: Escape}); result.Kind != CommandCancelled || err != nil {
		t.Fatal(result, err)
	}
}

func TestPaletteResizeBeforeRepaint(t *testing.T) {
	p, err := NewCommandPalette([]PaletteCommand{{Title: "Open"}, {Title: "Close"}})
	check(t, err)
	defer p.Close()
	a := &paletteApp{palette: p}
	s, err := NewTestScreen(a, 30, 6, Options{})
	check(t, err)
	defer s.Close()
	_, _, err = s.Step(0)
	check(t, err)
	check(t, s.Resize(10, 1))
	check(t, s.Resize(30, 6))
	// Both events arrive before the new grid has been painted.
	check(t, s.Feed([]byte("\x1b[<0;3;3M\r")))
	i, ok, err := p.Selected()
	check(t, err)
	if s.Finished() || a.last.Kind != CommandIgnored || !ok || i != 0 {
		t.Fatalf("stale choice: preview %d, result %+v, err %v", i, a.last, a.err)
	}
	_, _, err = s.Step(0)
	check(t, err)
	check(t, s.Feed([]byte("\x1b[<0;3;3M\r")))
	if !s.Finished() || a.last != (CommandResult{CommandChosen, 1}) {
		t.Fatal(a.last, a.err)
	}
}
