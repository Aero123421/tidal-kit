//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

import (
	"encoding/binary"
	"math"
	"unicode/utf8"
)

// Op identifies a drawing command for Batch.
type Op uint32

const (
	OpFill Op = iota + 1
	OpText
	OpLine
	OpProgress
)

// Command is one validated drawing operation. Fill uses Width, Height and Ch.
// Text uses Text and Width (0 means up to the right edge). Line uses X1,Y1
// in Braille subpixels. Progress uses Width and Value (fraction in [0,1]).
type Command struct {
	Op            Op
	X, Y          int
	Width, Height int
	Ch            rune
	Text          string
	X1, Y1        int
	Value         float64
	Style         Style
}

// Per-surface staging, protected by state.mu. Never keep commands or their
// strings, and wipe both text and encoded fill characters before unlocking.
type batchBuffers struct {
	table, text []byte
}

func (b *batchBuffers) reset() {
	for i := range b.table {
		b.table[i] = 0
	}
	for i := range b.text {
		b.text[i] = 0
	}
	b.table, b.text = b.table[:0], b.text[:0]
}

func (b *batchBuffers) encode(records []Command) error {
	const maxRecords, recordSize = 16384, 36
	if len(records) > maxRecords {
		return ErrRange
	}
	size := len(records) * recordSize
	b.table = growBounded(b.table, size, maxRecords*recordSize)[:size]
	textLen := 0
	for i, r := range records {
		if !r.Style.valid() || !valid(r.X, r.Y) {
			return ErrRange
		}
		var width, height, value int
		switch r.Op {
		case OpFill:
			if !valid(r.Width, r.Height) || !utf8.ValidRune(r.Ch) {
				return ErrRange
			}
			width, height, value = r.Width, r.Height, int(r.Ch)
		case OpText:
			if !valid(r.Width) || len(r.Text) > MaxText-textLen {
				return ErrRange
			}
			width, height, value = r.Width, len(r.Text), textLen
			if width == 0 {
				width = MaxAxis
			}
			textLen += len(r.Text)
		case OpLine:
			if !valid(r.X1, r.Y1) {
				return ErrRange
			}
			width, height = r.X1, r.Y1
		case OpProgress:
			if !valid(r.Width) || math.IsNaN(r.Value) || r.Value < 0 || r.Value > 1 {
				return ErrRange
			}
			width, value = r.Width, int(math.Round(r.Value*1000))
		default:
			return ErrRange
		}
		words := [...]uint32{
			uint32(r.Op), uint32(r.X), uint32(r.Y), uint32(width), uint32(height),
			uint32(value), uint32(r.Style.FG), uint32(r.Style.BG), uint32(r.Style.Attrs),
		}
		for j, word := range words {
			binary.LittleEndian.PutUint32(b.table[recordSize*i+4*j:], word)
		}
	}
	// Pack only after validation so even the first large batch needs one text buffer.
	if textLen > 0 {
		b.text = growBounded(b.text, textLen, MaxText)
		for i := range records {
			if records[i].Op == OpText {
				b.text = append(b.text, records[i].Text...)
			}
		}
	}
	return nil
}
