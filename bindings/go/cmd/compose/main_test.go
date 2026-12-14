package main

import (
	"strings"
	"testing"

	ui "github.com/Aero123421/tidal-kit/bindings/go/v2"
)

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
			if screen.Finished() || !app.rejected {
				t.Fatal("pasted Ctrl+S must reject the paste without submitting")
			}
			if tc.submit {
				if err := screen.Feed([]byte("\x1bOQ")); err != nil || screen.Finished() || app.rejected {
					t.Fatal("F2 should acknowledge and stay in the editor", err)
				}
			}
			if err := screen.Feed([]byte(tc.key)); err != nil {
				t.Fatal(err)
			}
			if err := screen.Timeout(); err != nil {
				t.Fatal(err)
			}
			if !screen.Finished() || app.submit != tc.submit || app.err != nil {
				t.Fatalf("finished = %v, submit = %v, err = %v", screen.Finished(), app.submit, app.err)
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
	show(12, 1, "draft")
	feed("!\x1b[D\x1b[200~\x1b[201~\x13\x13")
	show(12, 1, "Rejected F2")
	show(30, 2, "Input rejected  F2 Keep")
	if screen.Finished() || app.submit || !app.rejected {
		t.Fatal("submitted stale text")
	}
	feed("\x1b[1;2Q\x13") // Shift+F2 cannot acknowledge.
	if screen.Finished() || !app.rejected {
		t.Fatal("modified F2 acknowledged")
	}
	feed("\x7f\x13")
	if !screen.Finished() || app.rejected || !app.submit {
		t.Fatal("edit did not recover")
	}
	if got, err := editor.Text(); err != nil || got != "drat" {
		t.Fatal(got, err)
	}
}
