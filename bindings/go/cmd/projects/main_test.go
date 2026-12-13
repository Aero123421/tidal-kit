package main

import (
	"strings"
	"testing"

	ui "github.com/Aero123421/tidal-kit/bindings/go/v2"
)

func TestFilterPreviewAndChoose(t *testing.T) {
	picker, err := ui.NewPicker(labels)
	if err != nil {
		t.Fatal(err)
	}
	defer picker.Close()
	app := &projects{picker: picker}
	screen, err := ui.NewTestScreen(app, 80, 12, ui.Options{})
	if err != nil {
		t.Fatal(err)
	}
	defer screen.Close()
	if _, _, err := screen.Step(0); err != nil {
		t.Fatal(err)
	}
	if err := screen.Feed([]byte("日本")); err != nil {
		t.Fatal(err)
	}
	if _, _, err := screen.Step(0); err != nil {
		t.Fatal(err)
	}
	if got, err := screen.Snapshot(); err != nil || !strings.Contains(got, details[1]) ||
		!strings.Contains(got, "guide.md · 7 days") || !strings.Contains(got, "+78   −13") {
		t.Fatalf("filtered grid=%q err=%v", got, err)
	}

	if err := screen.Feed([]byte("\r")); err != nil { // Enter
		t.Fatal(err)
	}
	if app.err != nil || app.choice != labels[1] {
		t.Fatalf("choice=%q err=%v", app.choice, app.err)
	}
}
