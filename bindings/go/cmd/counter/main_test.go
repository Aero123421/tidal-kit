package main

import (
	"math"
	"strings"
	"testing"

	"github.com/Aero123421/tidal-kit/bindings/go/v2"
)

func frame(t *testing.T, screen *tidal.TestScreen) string {
	t.Helper()
	if _, _, err := screen.Step(0); err != nil {
		t.Fatal(err)
	}
	text, err := screen.Snapshot()
	if err != nil {
		t.Fatal(err)
	}
	return text
}

func TestEnterUpdatesTheCount(t *testing.T) {
	screen, err := tidal.NewTestScreen(&counter{}, 12, 1, tidal.Options{})
	if err != nil {
		t.Fatal(err)
	}
	defer screen.Close()
	if got := frame(t, screen); got != "カウント   0" {
		t.Fatalf("initial grid=%q", got)
	}
	if err := screen.Feed([]byte("\r")); err != nil { // Enter
		t.Fatal(err)
	}
	if got := frame(t, screen); got != "カウント   1" {
		t.Fatalf("after Enter grid=%q", got)
	}

	for width, want := range map[int]string{4: "1   \nEsc ", 12: "カウント   1\nEnter +1 Esc"} {
		if err := screen.Resize(width, 2); err != nil {
			t.Fatal(err)
		}
		if got := frame(t, screen); got != want {
			t.Fatalf("width=%d grid=%q, want %q", width, got, want)
		}
	}
}

func TestNarrowCounterKeepsWholeNumbersAndShortcuts(t *testing.T) {
	screen, err := tidal.NewTestScreen(&counter{count: 9}, 1, 1, tidal.Options{})
	if err != nil {
		t.Fatal(err)
	}
	defer screen.Close()
	if got := frame(t, screen); got != "9" {
		t.Fatalf("initial grid=%q", got)
	}
	if err := screen.Feed([]byte("\r")); err != nil {
		t.Fatal(err)
	}
	if got := frame(t, screen); got != "…" {
		t.Fatalf("after Enter grid=%q", got)
	}

	for _, tc := range []struct {
		width       int
		label, hint string
	}{
		{1, "…", ""}, {2, "10", ""},
		{3, "10", "Esc"}, {8, "10", "Esc"},
		{9, "10", "Enter Esc"}, {11, "10", "Enter Esc"},
		{12, "10", "Enter +1 Esc"}, {13, "カウント   10", "Enter +1 Esc"},
		{32, "カウント   10", "Enter +1 Esc"},
		{33, "カウント   10", "Enter / click  +1       Esc  quit"},
	} {
		if err := screen.Resize(tc.width, 2); err != nil {
			t.Fatal(err)
		}
		got := frame(t, screen)
		first, second, ok := strings.Cut(got, "\n")
		if !ok || strings.TrimRight(first, " ") != tc.label || strings.TrimRight(second, " ") != tc.hint {
			t.Fatalf("width=%d grid=%q, want %q and %q", tc.width, got, tc.label, tc.hint)
		}
	}
}

func TestCounterSaturates(t *testing.T) {
	c := counter{count: math.MaxUint64}
	c.Event(tidal.Event{Kind: tidal.Key, Code: tidal.Enter})
	if c.count != math.MaxUint64 {
		t.Fatalf("count wrapped to %d", c.count)
	}
}
