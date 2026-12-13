//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

/*
#include <tidal.h>
*/
import "C"

import (
	"errors"
	"math"
	"sync"
	"unicode/utf8"
	"unsafe"
)

// ErrTextAreaClosed reports use of a closed or uninitialized TextArea.
var ErrTextAreaClosed = errors.New("tidal: closed text area")

// TextArea owns a native multiline editor. Copies share a lock and lifetime.
// Call Close after use. Coordinate complete frames on one goroutine.
type TextArea struct{ state *textAreaHandle }

type textAreaHandle struct {
	mu  sync.Mutex
	ptr *C.tidal_textarea
}

// NewTextArea copies plain UTF-8 text and starts at its end. maxBytes must
// be 1..MaxText. Tab, LF and CRLF are allowed. A failed native create
// reports ErrRange, including when native storage is unavailable.
func NewTextArea(text string, maxBytes int) (*TextArea, error) {
	if C.tidal_version() != C.TIDAL_ABI_VERSION {
		return nil, ErrABI
	}
	if maxBytes < 1 || maxBytes > MaxText || len(text) > maxBytes {
		return nil, ErrRange
	}
	ptr := C.tidal_textarea_create((*C.uint8_t)(unsafe.Pointer(unsafe.StringData(text))), C.uint32_t(len(text)), C.uint32_t(maxBytes))
	if ptr == nil {
		return nil, ErrRange
	}
	return &TextArea{state: &textAreaHandle{ptr: ptr}}, nil
}

func (a *TextArea) acquire() (*textAreaHandle, error) {
	if a == nil || a.state == nil {
		return nil, ErrTextAreaClosed
	}
	st := a.state
	st.mu.Lock()
	if st.ptr == nil {
		st.mu.Unlock()
		return nil, ErrTextAreaClosed
	}
	return st, nil
}

// Close releases the editor once across all copies.
func (a *TextArea) Close() error {
	st, err := a.acquire()
	if err == nil {
		C.tidal_textarea_destroy(st.ptr)
		st.ptr = nil
		st.mu.Unlock()
	}
	return nil
}

// Set replaces all text, clears history and places the cursor at the end.
func (a *TextArea) Set(text string) error { return a.write(text, false) }

// Insert replaces the selection or inserts at the cursor.
func (a *TextArea) Insert(text string) error { return a.write(text, true) }

func (a *TextArea) write(text string, insert bool) error {
	if len(text) > MaxText {
		return ErrRange
	}
	st, err := a.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	data, n := (*C.uint8_t)(unsafe.Pointer(unsafe.StringData(text))), C.uint32_t(len(text))
	var ok C.uint32_t
	if insert {
		ok = C.tidal_textarea_insert(st.ptr, data, n)
	} else {
		ok = C.tidal_textarea_set(st.ptr, data, n)
	}
	if ok != 1 {
		return ErrRange
	}
	return nil
}

// Text returns a Go-owned copy, preserving tabs and line endings.
func (a *TextArea) Text() (string, error) {
	st, err := a.acquire()
	if err != nil {
		return "", err
	}
	defer st.mu.Unlock()
	n := C.tidal_textarea_text(st.ptr, nil, 0)
	if n > MaxText {
		return "", ErrABI
	}
	if n == 0 {
		return "", nil
	}
	buf := make([]byte, n)
	if C.tidal_textarea_text(st.ptr, (*C.uint8_t)(unsafe.Pointer(&buf[0])), n) != n || !utf8.Valid(buf) {
		return "", ErrABI
	}
	return string(buf), nil
}

// TextAreaState uses a zero-based cursor row and cell column. The selection
// is a half-open range of UTF-8 byte offsets, equal when empty.
type TextAreaState struct {
	Row, Column, LineCount       int
	SelectionStart, SelectionEnd int
}

// State returns the current cursor, line count and selection.
func (a *TextArea) State() (TextAreaState, error) {
	st, err := a.acquire()
	if err != nil {
		return TextAreaState{}, err
	}
	defer st.mu.Unlock()
	var words [5]C.uint32_t
	if C.tidal_textarea_state(st.ptr, &words[0]) != 1 {
		return TextAreaState{}, ErrABI
	}
	return TextAreaState{int(words[0]), int(words[1]), int(words[2]), int(words[3]), int(words[4])}, nil
}

// EditKind describes the editor's response to an event.
type EditKind uint32

const (
	EditIgnored  EditKind = C.TIDAL_EDIT_IGNORED
	EditMoved    EditKind = C.TIDAL_EDIT_MOVED
	EditEdited   EditKind = C.TIDAL_EDIT_EDITED
	EditRejected EditKind = C.TIDAL_EDIT_REJECTED
)

// Handle routes one event. Send paste events in order to the focused editor.
// EditRejected signals rejected input. A malformed Event returns ErrRange.
func (a *TextArea) Handle(e Event) (EditKind, error) {
	raw, err := encodeEvent(e)
	if err != nil {
		return EditIgnored, err
	}
	st, err := a.acquire()
	if err != nil {
		return EditIgnored, err
	}
	defer st.mu.Unlock()
	n := C.tidal_textarea_event(st.ptr, &raw[0])
	if n == math.MaxUint32 {
		return EditIgnored, ErrRange
	}
	if n > C.TIDAL_EDIT_REJECTED {
		return EditIgnored, ErrABI
	}
	return EditKind(n), nil
}

// Draw paints the editor and updates its mouse region. Drawing without
// focus cancels an unfinished paste.
func (a *TextArea) Draw(s *Surface, area Rect, focused bool, theme Theme) error {
	if !area.valid() || !theme.valid() {
		return ErrRange
	}
	editor, err := a.acquire()
	if err != nil {
		return err
	}
	defer editor.mu.Unlock()
	st, err := s.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	r, t := area.native(), theme.native()
	if C.tidal_textarea_draw(editor.ptr, st.ptr, &r, flag(focused), &t) != 1 {
		return ErrRange
	}
	return nil
}
