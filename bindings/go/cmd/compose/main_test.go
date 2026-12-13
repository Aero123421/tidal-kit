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
		{"submit", "\x13", true},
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
			if err := screen.Feed([]byte("a\r海\x1b[200~\x13\x1b[201~")); err != nil {
				t.Fatal(err)
			}
			if screen.Finished() || !app.rejected {
				t.Fatal("pasted Ctrl+S must reject the paste without submitting")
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
	grid, err := run(true)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Count(grid, "\n") != 11 || !strings.Contains(grid, "Compose") ||
		!strings.Contains(grid, "Release notes") || !strings.Contains(grid, "日本語のガイド") {
		t.Fatalf("unexpected snapshot %q", grid)
	}
}
