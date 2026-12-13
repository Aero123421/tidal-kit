// Pipe UTF-8 lines in, search on the controlling terminal, print selected lines.
package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"os/signal"
	"runtime"
	"strings"
	"syscall"
	"unicode"
	"unicode/utf8"

	"github.com/Aero123421/tidal-kit/bindings/go/v2"
)

func choose(args []string) error {
	multi := len(args) == 1 && args[0] == "--multi"
	if len(args) != 0 && !multi {
		const usage = "usage: choose [--multi] < lines.txt"
		if len(args) == 1 && (args[0] == "--help" || args[0] == "-h") {
			_, err := fmt.Println(usage + "\n--multi  Tab checks a row, Ctrl+T toggles matches, Enter prints in input order.")
			return err
		}
		return errors.New(usage)
	}

	const maxBytes = 256 * 1024
	info, err := os.Stdin.Stat()
	if err != nil {
		return err
	}
	if info.Mode()&os.ModeCharDevice != 0 {
		return errors.New("pipe or redirect UTF-8 lines into choose")
	}
	data, err := io.ReadAll(io.LimitReader(os.Stdin, maxBytes+1))
	if err != nil {
		return err
	}
	if len(data) == 0 || len(data) > maxBytes || !utf8.Valid(data) {
		return errors.New("expected 1 byte to 256 KiB of UTF-8 input")
	}

	var labels []string
	for input := string(data); input != ""; {
		if len(labels) == 4096 {
			return errors.New("too many labels (maximum 4096)")
		}
		label, rest, newline := strings.Cut(input, "\n")
		if newline {
			label = strings.TrimSuffix(label, "\r")
		}
		// Keep stdout safe to print, even if it goes directly to a terminal.
		if label == "" || len(label) > 4096 || strings.IndexFunc(label, unicode.IsControl) >= 0 {
			return errors.New("expected 1–4096 bytes per label without control characters")
		}
		labels = append(labels, label)
		input = rest
	}

	indices, err := prompt(labels, multi)
	if err != nil {
		return err
	}
	for _, i := range indices {
		if _, err := fmt.Println(labels[i]); err != nil {
			return err
		}
	}
	return nil
}

// Stop handling signals before writing results to a possibly blocked pipe.
func prompt(labels []string, multi bool) ([]uint32, error) {
	term := tidal.TerminalOptions{ControllingTTY: true}
	if runtime.GOOS != "windows" {
		term.InlineRows = 6
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM, syscall.SIGHUP)
	defer stop()
	if multi {
		return tidal.PickManyContext(ctx, labels, term)
	}
	i, ok, err := tidal.PickContext(ctx, labels, term)
	if err != nil || !ok {
		return nil, err
	}
	return []uint32{uint32(i)}, nil
}

func main() {
	if err := choose(os.Args[1:]); err != nil {
		fmt.Fprintln(os.Stderr, "choose:", err)
		os.Exit(1)
	}
}
