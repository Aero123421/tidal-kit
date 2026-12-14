package main

import (
	"testing"

	"github.com/Aero123421/tidal-kit/bindings/go/v2"
)

func TestEnterUpdatesTheCount(t *testing.T) {
	screen, err := tidal.NewTestScreen(&counter{}, 12, 1, tidal.Options{})
	if err != nil {
		t.Fatal(err)
	}
	defer screen.Close()
	if _, _, err := screen.Step(0); err != nil {
		t.Fatal(err)
	}
	if got, err := screen.Snapshot(); err != nil || got != "カウント   0" {
		t.Fatalf("initial grid=%q err=%v", got, err)
	}

	if err := screen.Feed([]byte("\r")); err != nil { // Enter
		t.Fatal(err)
	}
	if _, _, err := screen.Step(0); err != nil {
		t.Fatal(err)
	}
	if got, err := screen.Snapshot(); err != nil || got != "カウント   1" {
		t.Fatalf("after Enter grid=%q err=%v", got, err)
	}

	for width, want := range map[int]string{4: "1   \nEsc ", 12: "カウント   1\nEnter +1 Esc"} {
		if err := screen.Resize(width, 2); err != nil {
			t.Fatal(err)
		}
		if _, _, err := screen.Step(0); err != nil {
			t.Fatal(err)
		}
		if got, err := screen.Snapshot(); err != nil || got != want {
			t.Fatalf("width=%d grid=%q err=%v", width, got, err)
		}
	}
}
