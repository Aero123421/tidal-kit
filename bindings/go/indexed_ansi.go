//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

/*
#include <tidal.h>
*/
import "C"

import (
	"errors"
	"sync"
	"unicode/utf8"
	"unsafe"
)

// ErrIndexedANSIClosed reports use of a closed or uninitialized IndexedANSILine.
var ErrIndexedANSIClosed = errors.New("tidal: closed indexed ANSI line")

// IndexedANSILine owns a copy of one log line with checkpoints for repeated
// horizontal scrolling. Copies share the lock and lifetime. Call Close when
// done. The index can outlive any Surface. For one draw use Surface.ANSILine.
type IndexedANSILine struct{ state *indexedANSIState }

type indexedANSIState struct {
	mu  sync.Mutex
	ptr *C.tidal_ansi_index
	// Find and draw each borrow this scratch space only while mu is held.
	words [5]C.uint32_t
}

// NewIndexedANSILine copies bytes before the first LF. The whole input must
// fit MaxText bytes. As with ANSIWidth, tabStop is 1..255 or zero for four.
func NewIndexedANSILine(text string, tabStop int) (*IndexedANSILine, error) {
	if len(text) > MaxText || tabStop < 0 || tabStop > 255 {
		return nil, ErrRange
	}
	if C.tidal_version() != C.TIDAL_ABI_VERSION {
		return nil, ErrABI
	}
	ptr := C.tidal_ansi_index_create((*C.char)(unsafe.Pointer(unsafe.StringData(text))),
		C.uint32_t(len(text)), ansiTabStop(tabStop))
	if ptr == nil {
		return nil, ErrMemory
	}
	return &IndexedANSILine{state: &indexedANSIState{ptr: ptr}}, nil
}

func (l *IndexedANSILine) acquire() (*indexedANSIState, error) {
	if l == nil || l.state == nil {
		return nil, ErrIndexedANSIClosed
	}
	st := l.state
	st.mu.Lock()
	if st.ptr == nil {
		st.mu.Unlock()
		return nil, ErrIndexedANSIClosed
	}
	return st, nil
}

// Close releases the line and index once across all copies.
func (l *IndexedANSILine) Close() error {
	st, err := l.acquire()
	if err == nil {
		C.tidal_ansi_index_destroy(st.ptr)
		st.ptr = nil
		st.mu.Unlock()
	}
	return nil
}

// Width returns the number of display columns before scrolling or clipping.
func (l *IndexedANSILine) Width() (int, error) {
	st, err := l.acquire()
	if err != nil {
		return 0, err
	}
	defer st.mu.Unlock()
	n := C.tidal_ansi_index_width(st.ptr)
	if n == C.TIDAL_RENDER_ERROR {
		return 0, ErrRange
	}
	return int(n), nil
}

// Find returns the first visible literal match as unscrolled display columns
// [start, end). Matching uses Unicode simple case folding across SGR changes.
// Tabs match spaces and partial glyphs include all their cells. An empty
// query returns ok=false. Use valid UTF-8 up to MaxQueryBytes.
func (l *IndexedANSILine) Find(query string) (start, end int, ok bool, err error) {
	return l.FindWithOptions(query, ANSIFindOptions{})
}

// ANSIFindOptions controls IndexedANSILine.FindWithOptions. The zero value matches Find.
type ANSIFindOptions struct {
	CaseSensitive bool // Match exact text without Unicode simple case folding.
	Backward      bool // Return the last match, including overlapping matches.
}

// FindWithOptions works like Find with optional case sensitivity and last-match
// selection. The result always runs left to right in unscrolled columns [start, end).
func (l *IndexedANSILine) FindWithOptions(query string, opts ANSIFindOptions) (start, end int, ok bool, err error) {
	if len(query) > MaxQueryBytes || !utf8.ValidString(query) {
		return 0, 0, false, ErrRange
	}
	st, err := l.acquire()
	if err != nil {
		return 0, 0, false, err
	}
	defer st.mu.Unlock()
	var flags C.uint32_t
	if opts.Backward {
		flags |= C.TIDAL_SEARCH_BACKWARD
	}
	if !opts.CaseSensitive {
		flags |= C.TIDAL_SEARCH_IGNORE_CASE
	}
	switch C.tidal_ansi_index_find_ex(st.ptr, (*C.char)(unsafe.Pointer(unsafe.StringData(query))),
		C.uint32_t(len(query)), flags, &st.words[0]) {
	case 0:
		return 0, 0, false, nil
	case 1:
		return int(st.words[0]), int(st.words[1]), true, nil
	default:
		return 0, 0, false, ErrRange
	}
}

// ANSIHighlight overrides styling in unscrolled columns [Start, End), even
// in plain mode. Nil Style swaps the base colors and clears attributes.
type ANSIHighlight struct {
	Start, End int
	Style      *Style
}

// IndexedANSIOptions follows ANSIOptions but the index sets the tab stop.
type IndexedANSIOptions struct {
	Style     Style
	Scroll    int // Display columns to skip.
	Colors    ANSIColors
	Ellipsis  bool // Mark right clipping with … in the last available cell.
	Highlight *ANSIHighlight
}

// IndexedANSILine draws a window of a prepared log line and returns the
// columns painted. Invalid colors or ranges return ErrRange without drawing.
// For untrusted logs choose ANSIPlain and a readable Style.
func (s *Surface) IndexedANSILine(x, y, maxColumns int, line *IndexedANSILine, opts IndexedANSIOptions) (int, error) {
	if !valid(x, y, maxColumns, opts.Scroll) || !opts.Style.valid() || opts.Colors > ANSIPlain {
		return 0, ErrRange
	}
	index, err := line.acquire()
	if err != nil {
		return 0, err
	}
	defer index.mu.Unlock()
	var mark *C.uint32_t
	if h := opts.Highlight; h != nil {
		style := Style{FG: opts.Style.BG, BG: opts.Style.FG}
		if h.Style != nil {
			style = *h.Style
		}
		if !valid(h.Start, h.End) || !style.valid() {
			return 0, ErrRange
		}
		index.words = [5]C.uint32_t{C.uint32_t(h.Start), C.uint32_t(h.End),
			C.uint32_t(style.FG), C.uint32_t(style.BG), C.uint32_t(style.Attrs)}
		mark = &index.words[0]
	}
	st, err := s.acquire()
	if err != nil {
		return 0, err
	}
	defer st.mu.Unlock()
	n := C.tidal_ansi_index_draw(st.ptr, index.ptr, C.uint32_t(x), C.uint32_t(y), C.uint32_t(maxColumns),
		C.uint32_t(opts.Style.FG), C.uint32_t(opts.Style.BG), C.uint32_t(opts.Style.Attrs),
		C.uint32_t(opts.Scroll), C.uint32_t(opts.Colors), flag(opts.Ellipsis), mark)
	if n == C.TIDAL_RENDER_ERROR {
		return 0, ErrRange
	}
	return int(n), nil
}

// IndexedANSILine draws as Surface.IndexedANSILine in local, clipped cells.
func (c Canvas) IndexedANSILine(x, y, maxColumns int, line *IndexedANSILine, opts IndexedANSIOptions) (int, error) {
	r := c.row(x, y, maxColumns)
	return c.surface.IndexedANSILine(r.X, r.Y, r.Width, line, opts)
}
