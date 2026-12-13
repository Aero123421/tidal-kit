//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

/*
#include <tidal.h>

// Keep both output buffers on the C stack. As with go_measure_image,
// void * avoids boxing incomplete pointer types on older Go versions.
typedef struct { uint32_t words[14], ok; } go_cell_result;
typedef struct { uint32_t words[2], ok; } go_cursor_result;

static go_cell_result go_cell_at(void *ctx, uint32_t x, uint32_t y) {
    go_cell_result r = {0};
    r.ok = tidal_cell_at(ctx, x, y, r.words);
    return r;
}

static go_cursor_result go_text_cursor(void *ctx) {
    go_cursor_result r = {0};
    r.ok = tidal_text_cursor(ctx, r.words);
    return r;
}
*/
import "C"

import (
	"encoding/binary"
	"unsafe"
)

// Cell is a copy of one grid cell before any output color conversion.
// Runes holds one zero-padded cluster. Width is 1 or 2 for its first
// column and 0 for the continuation of a wide glyph.
type Cell struct {
	Runes [10]rune
	Width int
	Style Style
}

// Text returns the cluster as UTF-8, or "" for a continuation cell.
func (c Cell) Text() string {
	n := 0
	for n < len(c.Runes) && c.Runes[n] != 0 {
		n++
	}
	return string(c.Runes[:n])
}

// The native inspection arrays are little-endian on every platform.
func cellWord(word *C.uint32_t) uint32 {
	return binary.LittleEndian.Uint32((*[4]byte)(unsafe.Pointer(word))[:])
}

// CellAt inspects the current grid without rendering or committing a diff.
// It returns ok=false for coordinates outside the grid or cells covered by
// a pending high-resolution image. A continuation cell has ok=true.
func (s *Surface) CellAt(x, y int) (cell Cell, ok bool, err error) {
	st, err := s.acquire()
	if err != nil {
		return Cell{}, false, err
	}
	defer st.mu.Unlock()
	if x < 0 || y < 0 || x >= st.w || y >= st.h {
		return Cell{}, false, nil
	}
	r := C.go_cell_at(unsafe.Pointer(st.ptr), C.uint32_t(x), C.uint32_t(y))
	if r.ok == 0 {
		return Cell{}, false, nil
	}
	for i := range cell.Runes {
		cp := cellWord(&r.words[i])
		if cp == 0 {
			break
		}
		cell.Runes[i] = rune(cp)
	}
	cell.Width = int(cellWord(&r.words[10]))
	cell.Style = Style{
		FG:    Color(cellWord(&r.words[11])),
		BG:    Color(cellWord(&r.words[12])),
		Attrs: Attrs(cellWord(&r.words[13])),
	}
	return cell, true, nil
}

// TextCursor returns the requested absolute text input position in cells.
// When no position is requested, ok is false.
func (s *Surface) TextCursor() (x, y int, ok bool, err error) {
	st, err := s.acquire()
	if err != nil {
		return 0, 0, false, err
	}
	defer st.mu.Unlock()
	r := C.go_text_cursor(unsafe.Pointer(st.ptr))
	return int(cellWord(&r.words[0])), int(cellWord(&r.words[1])), r.ok != 0, nil
}

// SetTextCursor requests a terminal cursor position for text input and IME
// placement. It does not paint a caret or change cursor visibility. Inline
// sessions only honor row zero. Clear and size changes remove the request.
func (s *Surface) SetTextCursor(x, y int) error {
	if !valid(x, y) {
		return ErrRange
	}
	return s.setTextCursor(x, y, true)
}

// ClearTextCursor removes the input position without changing any cells.
func (s *Surface) ClearTextCursor() error {
	return s.setTextCursor(0, 0, false)
}

func (s *Surface) setTextCursor(x, y int, visible bool) error {
	st, err := s.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	if C.tidal_set_text_cursor(st.ptr, C.uint32_t(x), C.uint32_t(y), flag(visible)) == 0 {
		return ErrRange
	}
	return nil
}

// ANSIColors selects which SGR changes ANSILine accepts.
type ANSIColors uint32

const (
	ANSIAll        ANSIColors = C.TIDAL_ANSI_ALL        // Accept colors and attributes.
	ANSIForeground ANSIColors = C.TIDAL_ANSI_FOREGROUND // Protect base background and reverse.
	ANSIPlain      ANSIColors = C.TIDAL_ANSI_PLAIN      // Keep the base style throughout.
)

// ANSIOptions applies to a single line. SGR resets restore Style.
// The zero value accepts all supported styling and uses four-cell tab stops.
type ANSIOptions struct {
	Style   Style
	Scroll  int // Skip this many display cells before drawing.
	TabStop int // Tab width in cells, 1..255. Zero selects four.
	Colors  ANSIColors
}

func ansiTabStop(n int) C.uint32_t {
	if n == 0 {
		return 4
	}
	return C.uint32_t(n)
}

// ANSIWidth measures one line as ANSILine would before scrolling and
// clipping. The first LF ends the line. Use the same TabStop as for drawing.
func ANSIWidth(text string, tabStop int) (int, error) {
	if len(text) > MaxText || tabStop < 0 || tabStop > 255 {
		return 0, ErrRange
	}
	n := C.tidal_ansi_width((*C.char)(unsafe.Pointer(unsafe.StringData(text))), C.uint32_t(len(text)), ansiTabStop(tabStop))
	if n == C.TIDAL_RENDER_ERROR {
		return 0, ErrRange
	}
	return int(n), nil
}

// ANSILine draws one line of up to MaxText bytes, returning the number of
// cells written. It expands tabs, stops at LF and skips terminal commands
// including hyperlinks. Clipped halves of wide glyphs become styled spaces.
// Input styling can disguise text. Use ANSIPlain and a trusted Style when
// reading untrusted logs. No input escape sequence is forwarded to the terminal.
func (s *Surface) ANSILine(x, y, maxColumns int, text string, opts ANSIOptions) (int, error) {
	if !valid(x, y, maxColumns, opts.Scroll) || len(text) > MaxText || !opts.Style.valid() ||
		opts.TabStop < 0 || opts.TabStop > 255 || opts.Colors > ANSIPlain {
		return 0, ErrRange
	}
	st, err := s.acquire()
	if err != nil {
		return 0, err
	}
	defer st.mu.Unlock()
	n := C.tidal_ansi_line(st.ptr, C.uint32_t(x), C.uint32_t(y), C.uint32_t(maxColumns),
		(*C.char)(unsafe.Pointer(unsafe.StringData(text))), C.uint32_t(len(text)),
		C.uint32_t(opts.Style.FG), C.uint32_t(opts.Style.BG), C.uint32_t(opts.Style.Attrs),
		C.uint32_t(opts.Scroll), ansiTabStop(opts.TabStop), C.uint32_t(opts.Colors))
	if n == C.TIDAL_RENDER_ERROR {
		return 0, ErrRange
	}
	return int(n), nil
}
