//go:build cgo && windows && amd64

package tidal

import "testing"

func TestWindowsTerminalOptions(t *testing.T) {
	if err := (TerminalOptions{}).checkPlatform(); err != nil {
		t.Fatal(err)
	}
	for _, term := range []TerminalOptions{
		{ControllingTTY: true},
		{InlineRows: 1},
		{ControllingTTY: true, InlineRows: 6},
	} {
		if err := Run(noopApp{}, Options{Terminal: term}); err != ErrTerminalUnsupported {
			t.Errorf("Run with %+v returned %v", term, err)
		}
		if index, ok, err := PickWithOptions([]string{"test"}, term); index != 0 || ok || err != ErrTerminalUnsupported {
			t.Errorf("PickWithOptions with %+v returned %d, %v, %v", term, index, ok, err)
		}
	}
}
