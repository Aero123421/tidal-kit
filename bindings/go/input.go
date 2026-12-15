//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

/*
#include <tidal.h>
*/
import "C"

import (
	"encoding/binary"
	"math"
	"unsafe"
)

type EventKind uint32

const (
	Key EventKind = iota + 1
	Mouse
	Focus
	PasteBegin
	PasteByte
	PasteEnd
)

type Modifiers uint32

const (
	Ctrl Modifiers = 1 << iota
	Alt
	Shift
)

type KeyCode uint32

const (
	Char KeyCode = iota
	Enter
	Tab
	Escape
	Backspace
	Up
	Down
	Left
	Right
	Home
	End
	PageUp
	PageDown
	Insert
	Delete
	F1
	F2
	F3
	F4
	F5
	F6
	F7
	F8
	F9
	F10
	F11
	F12
)

type MouseButton uint32

const (
	MouseLeft MouseButton = iota
	MouseMiddle
	MouseRight
	MouseNone
	WheelUp
	WheelDown
	WheelLeft
	WheelRight
)

type MouseAction uint32

const (
	Press MouseAction = iota
	Release
	Move
)

// Event is a decoded VT input event. Fields apply according to Kind.
// Byte is untrusted pasted data, not a shortcut or terminal output.
type Event struct {
	Kind    EventKind
	Mods    Modifiers
	Code    KeyCode
	Rune    rune
	Button  MouseButton
	Action  MouseAction
	X, Y    int
	Focused bool
	Byte    byte
}

// MousePixels is an optional sample paired with a mouse event. X and Y are
// absolute zero-based terminal pixels, independent of the wire origin.
// The zero value means only cell coordinates are available.
type MousePixels struct {
	X, Y                  int
	CellWidth, CellHeight int
}

// Available reports whether the terminal supplied an exact sample.
func (p MousePixels) Available() bool {
	return p.CellWidth > 0 && p.CellHeight > 0
}

// Native pointer records use unsigned 16-bit positions and cell sizes.
func (p MousePixels) matches(e Event) bool {
	return e.Kind == Mouse && p.Available() &&
		uint(p.X) <= math.MaxUint16 && uint(p.Y) <= math.MaxUint16 &&
		p.CellWidth <= math.MaxUint16 && p.CellHeight <= math.MaxUint16 &&
		p.X/p.CellWidth == e.X && p.Y/p.CellHeight == e.Y
}

// MousePosition returns the center of the reported pixel in fractional
// terminal cells, or the center of the event's cell without a sample.
// Like X and Y, a release position can be outside the screen.
func (e Event) MousePosition(p MousePixels) (x, y float64) {
	if p.Available() {
		return (float64(p.X) + 0.5) / float64(p.CellWidth), (float64(p.Y) + 0.5) / float64(p.CellHeight)
	}
	return float64(e.X) + 0.5, float64(e.Y) + 0.5
}

// Parser stores a partial input sequence. Its zero value is ready to use.
// Use it from one goroutine, do not copy it after first use, and never
// call its methods within an emit callback.
type Parser struct {
	buf []byte
	raw [6]C.uint32_t
}

func (p *Parser) Reset() {
	if p.buf == nil {
		p.buf = make([]byte, int(C.tidal_parser_size()))
	}
	C.tidal_parser_reset(unsafe.Pointer(&p.buf[0]))
}

// Ignore pointer reports before the parser associates a trailing Enter with
// a stale click. Older ABI 1 libraries ignore TIDAL_INLINE_INPUT (259).
func (p *Parser) resetInline() {
	p.Reset()
	C.tidal_parser_step(unsafe.Pointer(unsafe.SliceData(p.buf)), 259, &p.raw[0])
}

// Sample the layout on both sides of a read without locking across callbacks.
func (p *Parser) feedRead(s *Surface, data []byte, emit func(Event)) error {
	if len(data) == 0 {
		return nil
	}
	if p.buf == nil {
		p.Reset()
	}
	buf := unsafe.Pointer(unsafe.SliceData(p.buf))
	st, err := s.acquire()
	if err != nil {
		return err
	}
	ok := C.tidal_parser_begin_read(buf, st.ptr)
	st.mu.Unlock()
	if ok != 1 {
		return ErrClosed
	}
	p.Feed(data, emit)
	// Tab may have moved focus before a partial opener in this same read.
	st, err = s.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	if C.tidal_parser_end_read(buf, st.ptr) != 1 {
		return ErrClosed
	}
	return nil
}

// RetirePointer discards any partial mouse press or move after a resize
// or target change. Call between Feed calls. Keys, paste data and releases
// of previously accepted presses still arrive. Older ABI 1 libraries
// ignore TIDAL_RETIRE_POINTER (action 258).
func (p *Parser) RetirePointer() {
	if p.buf != nil {
		C.tidal_parser_step(unsafe.Pointer(unsafe.SliceData(p.buf)), 258, &p.raw[0])
	}
}

// TIDAL_RETIRE_FOCUS also retires a paste split across terminal reads.
func (p *Parser) retireFocus() {
	if p.buf != nil {
		C.tidal_parser_step(unsafe.Pointer(unsafe.SliceData(p.buf)), 260, &p.raw[0])
	}
}

// Feed emits events synchronously without retaining input.
func (p *Parser) Feed(data []byte, emit func(Event)) {
	for _, b := range data {
		p.step(uint32(b), emit)
	}
}

// Timeout resolves partial sequences after a short idle interval (e.g. 35 ms).
func (p *Parser) Timeout(emit func(Event)) {
	p.step(C.TIDAL_TIMEOUT, emit)
}

func (p *Parser) step(action uint32, emit func(Event)) {
	if p.buf == nil {
		p.Reset()
	}
	for {
		// SliceData keeps the slice header out of older cgo argument checks.
		ok := C.tidal_parser_step(unsafe.Pointer(unsafe.SliceData(p.buf)), C.uint32_t(action), &p.raw[0])
		if ok == 0 {
			return
		}
		emit(decodeEvent(decodeWords(&p.raw)))
		action = C.TIDAL_DRAIN
	}
}

func decodeWords(raw *[6]C.uint32_t) [6]uint32 {
	data := (*[24]byte)(unsafe.Pointer(raw))
	var words [6]uint32
	for i := range words {
		words[i] = binary.LittleEndian.Uint32(data[4*i:])
	}
	return words
}

func decodeEvent(words [6]uint32) Event {
	e := Event{Kind: EventKind(words[0]), Mods: Modifiers(words[3])}
	switch e.Kind {
	case Key:
		e.Code, e.Rune = KeyCode(words[1]), rune(words[2])
	case Mouse:
		e.Button, e.Action = MouseButton(words[1]), MouseAction(words[2])
		e.X, e.Y = int(words[4]), int(words[5])
	case Focus:
		e.Focused = words[2] != 0
	case PasteByte:
		e.Byte = byte(words[2])
	}

	return e
}
