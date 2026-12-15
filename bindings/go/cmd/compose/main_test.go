package main

import (
	"strings"
	"testing"

	ui "github.com/Aero123421/tidal-kit/bindings/go/v2"
)

func rejected(t *testing.T, editor *ui.TextArea) bool {
	t.Helper()
	state, err := editor.SubmissionState()
	if err != nil {
		t.Fatal(err)
	}
	return state == ui.SubmitRejected
}

func TestCompose(t *testing.T) {
	for _, tc := range []struct {
		name, key string
		submit    bool
	}{
		{"keep then submit", "\x13", true},
		{"escape", "\x1b", false},
		{"interrupt", "\x03", false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			editor, err := ui.NewTextArea("", 64<<10)
			if err != nil {
				t.Fatal(err)
			}
			defer editor.Close()
			app := &compose{editor: editor}
			screen, err := ui.NewTestScreen(app, 60, 12, ui.Options{})
			if err != nil {
				t.Fatal(err)
			}
			defer screen.Close()
			if err := screen.Feed([]byte("\x1b[Ostray\x13\x1b[I")); err != nil || screen.Finished() {
				t.Fatal("unfocused submit", err)
			}
			if err := screen.Feed([]byte("a\r海\x1b[200~\x13\x1b[201~")); err != nil {
				t.Fatal(err)
			}
			if screen.Finished() || !rejected(t, editor) {
				t.Fatal("pasted Ctrl+S must reject the paste without submitting")
			}
			if tc.submit {
				if err := screen.Feed([]byte("\x1bOQ")); err != nil || screen.Finished() || rejected(t, editor) {
					t.Fatal("F2 should acknowledge and stay in the editor", err)
				}
			}
			if err := screen.Feed([]byte(tc.key)); err != nil {
				t.Fatal(err)
			}
			if err := screen.Timeout(); err != nil {
				t.Fatal(err)
			}
			if !screen.Finished() || (app.output != nil) != tc.submit || app.err != nil {
				t.Fatalf("finished = %v, submit = %v, err = %v", screen.Finished(), app.output != nil, app.err)
			}
			if tc.submit && *app.output != "a\n海" {
				t.Fatal(*app.output)
			}
			if got, err := editor.Text(); err != nil || got != "a\n海" {
				t.Fatalf("text = %q, err = %v", got, err)
			}
		})
	}
}

func TestSnapshot(t *testing.T) {
	grid, err := run([]string{"--snapshot"})
	if err != nil {
		t.Fatal(err)
	}
	if strings.Count(grid, "\n") != 11 || !strings.Contains(grid, "Compose") ||
		!strings.Contains(grid, "Release notes") || !strings.Contains(grid, "日本語のガイド") {
		t.Fatalf("unexpected snapshot %q", grid)
	}
}

func TestSnapshotSizeWithWrap(t *testing.T) {
	for _, args := range [][]string{
		{"--snapshot", "14", "4", "--wrap=word"},
		{"--wrap=prose", "--snapshot", "14", "4"},
	} {
		grid, err := run(args)
		rows := strings.Split(grid, "\n")
		if err != nil || len(rows) != 4 {
			t.Fatalf("%q: %q %v", args, grid, err)
		}
		for _, row := range rows {
			if w, err := ui.Width(row); err != nil || w != 14 {
				t.Fatalf("%q: %q width %d, %v", args, row, w, err)
			}
		}
	}
}

func TestComposeRequiresRecovery(t *testing.T) {
	editor, err := ui.NewTextArea("draft", 5)
	if err != nil {
		t.Fatal(err)
	}
	defer editor.Close()
	app := &compose{editor: editor}
	screen, err := ui.NewTestScreen(app, 60, 12, ui.Options{})
	if err != nil {
		t.Fatal(err)
	}
	defer screen.Close()
	feed := func(keys string) {
		t.Helper()
		if err := screen.Feed([]byte(keys)); err != nil {
			t.Fatal(err)
		}
	}
	show := func(w, h int, want string) {
		t.Helper()
		if err := screen.Resize(w, h); err != nil {
			t.Fatal(err)
		}
		if _, _, err := screen.Step(0); err != nil {
			t.Fatal(err)
		}
		if grid, err := screen.Snapshot(); err != nil || !strings.Contains(grid, want) {
			t.Fatalf("want %q at %dx%d, got %q, %v", want, w, h, grid, err)
		}
	}
	show(60, 3, "Ctrl+S Submit   Enter New line   Esc Cancel")
	show(36, 3, "Ctrl+S Submit  Enter Newline  Esc")
	show(12, 1, "draft")
	feed("!\x1b[D\x1b[200~\x1b[201~\x13\x13")
	show(1, 1, "!")
	show(12, 1, "! F2 Keep")
	show(24, 2, "! Rejected  F2 Keep  Esc")
	if screen.Finished() || app.output != nil || !rejected(t, editor) {
		t.Fatal("submitted stale text")
	}
	feed("\x1b[1;2Q\x13") // Shift+F2 cannot acknowledge.
	if screen.Finished() || !rejected(t, editor) {
		t.Fatal("modified F2 acknowledged")
	}
	feed("\x7f\x13")
	if !screen.Finished() || rejected(t, editor) || app.output == nil {
		t.Fatal("edit did not recover")
	}
	if *app.output != "drat" {
		t.Fatal(*app.output)
	}
}

func TestCommandsDuringPaste(t *testing.T) {
	editor, err := ui.NewTextArea("", 8)
	if err != nil {
		t.Fatal(err)
	}
	defer editor.Close()
	app := &compose{editor: editor}
	app.Event(ui.Event{Kind: ui.PasteBegin})
	app.Event(ui.Event{Kind: ui.PasteByte, Byte: 'x'})
	app.Event(ui.Event{Kind: ui.Key, Code: ui.F2})
	submit := ui.Event{Kind: ui.Key, Code: ui.Char, Mods: ui.Ctrl, Rune: 's'}
	if app.Event(submit) != ui.Redraw || app.output != nil {
		t.Fatal("submitted during paste")
	}
	if state, err := editor.SubmissionState(); err != nil || state != ui.SubmitPendingPaste {
		t.Fatal(state, err)
	}
	for width, expected := range map[int]string{1: "…", 8: "Pasting…"} {
		s, err := ui.New(width, 2)
		if err != nil {
			t.Fatal(err)
		}
		defer s.Close()
		if err := app.Draw(s); err != nil {
			t.Fatal(err)
		}
		if grid, err := s.Snapshot(); err != nil || !strings.HasSuffix(grid, expected) {
			t.Fatal(grid, err)
		}
	}
	app.Event(ui.Event{Kind: ui.PasteEnd})
	if app.Event(submit) != ui.Quit || app.output == nil || *app.output != "x" {
		t.Fatal("paste did not finish")
	}
}
