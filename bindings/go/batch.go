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

func encodeBatch(records []Command) ([]byte, []byte, error) {
	if len(records) > 16384 {
		return nil, nil, ErrRange
	}
	table := make([]byte, len(records)*36)
	var strings []byte
	for i, r := range records {
		if !r.Style.valid() || !valid(r.X, r.Y) {
			return nil, nil, ErrRange
		}
		var width, height, value int
		switch r.Op {
		case OpFill:
			if !valid(r.Width, r.Height) || !utf8.ValidRune(r.Ch) {
				return nil, nil, ErrRange
			}
			width, height, value = r.Width, r.Height, int(r.Ch)
		case OpText:
			if !valid(r.Width) || len(r.Text) > MaxText-len(strings) {
				return nil, nil, ErrRange
			}
			width, height, value = r.Width, len(r.Text), len(strings)
			if width == 0 {
				width = MaxAxis
			}
			strings = append(strings, r.Text...)
		case OpLine:
			if !valid(r.X1, r.Y1) {
				return nil, nil, ErrRange
			}
			width, height = r.X1, r.Y1
		case OpProgress:
			if !valid(r.Width) || math.IsNaN(r.Value) || r.Value < 0 || r.Value > 1 {
				return nil, nil, ErrRange
			}
			width, value = r.Width, int(math.Round(r.Value*1000))
		default:
			return nil, nil, ErrRange
		}
		words := [...]uint32{
			uint32(r.Op), uint32(r.X), uint32(r.Y), uint32(width), uint32(height),
			uint32(value), uint32(r.Style.FG), uint32(r.Style.BG), uint32(r.Style.Attrs),
		}
		for j, word := range words {
			binary.LittleEndian.PutUint32(table[36*i+4*j:], word)
		}
	}
	return table, strings, nil
}
