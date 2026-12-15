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

// ErrDiffClosed reports use of a closed or uninitialized DiffView.
var ErrDiffClosed = errors.New("tidal: closed diff view")

// DiffInfo describes the indexed patch and current display. Rows counts
// unified rows including hunk headers and notes. Selected and Hunk are
// zero-based and valid only when HasSelection and HasHunk respectively are
// true. Offset counts horizontal display cells. Split is the active layout.
type DiffInfo struct {
	Files, Hunks, Additions, Deletions, Rows int
	Selected, Hunk                           int
	HasSelection, HasHunk                    bool
	Split                                    bool
	Offset                                   int
}

// DiffRowKind describes the role of a unified patch row.
type DiffRowKind uint32

const (
	DiffHeader  DiffRowKind = C.TIDAL_DIFF_HEADER
	DiffContext DiffRowKind = C.TIDAL_DIFF_CONTEXT
	DiffAdded   DiffRowKind = C.TIDAL_DIFF_ADDED
	DiffRemoved DiffRowKind = C.TIDAL_DIFF_REMOVED
	DiffNote    DiffRowKind = C.TIDAL_DIFF_NOTE
)

// DiffRow is a Go-owned copy. Index and Hunk are zero-based. OldLine and
// NewLine are one-based, with zero for an absent side. Text omits the line
// ending and source marker but keeps header and note prefixes. Path is a
// display label, not a trusted filesystem path. Both strings can contain
// NUL or terminal controls. Escape them before writing to a terminal.
type DiffRow struct {
	Index            int
	Kind             DiffRowKind
	Text, Path       string
	Hunk             int
	OldLine, NewLine uint32
}

// DiffView owns a read-only native patch and navigation state. Copies share a
// lock and lifetime. Call Close after use and coordinate frames on one goroutine.
type DiffView struct{ state *diffState }

type diffState struct {
	mu  sync.Mutex
	ptr *C.tidal_diff
}

// NewDiffView copies a UTF-8 unified patch of up to 8 MiB, 100000 indexed
// rows and 10000 hunks. An empty patch is valid. ErrRange includes malformed
// or excessive patches and native allocation failure during parsing.
func NewDiffView(patch string) (*DiffView, error) {
	if C.tidal_version() != C.TIDAL_ABI_VERSION {
		return nil, ErrABI
	}
	if len(patch) > 8<<20 || !utf8.ValidString(patch) {
		return nil, ErrRange
	}
	// Only the native parser knows which input lines become indexed rows.
	ptr := C.tidal_diff_create((*C.uint8_t)(unsafe.Pointer(unsafe.StringData(patch))), C.uint32_t(len(patch)))
	if ptr == nil {
		return nil, ErrRange
	}
	return &DiffView{state: &diffState{ptr: ptr}}, nil
}

func (v *DiffView) acquire() (*diffState, error) {
	if v == nil || v.state == nil {
		return nil, ErrDiffClosed
	}
	st := v.state
	st.mu.Lock()
	if st.ptr == nil {
		st.mu.Unlock()
		return nil, ErrDiffClosed
	}
	return st, nil
}

// Close releases the patch and view once across all copies.
func (v *DiffView) Close() error {
	st, err := v.acquire()
	if err == nil {
		C.tidal_diff_destroy(st.ptr)
		st.ptr = nil
		st.mu.Unlock()
	}
	return nil
}

// SetSplit requests paired rows. Draw falls back to unified mode below
// 72 columns. Read Info after drawing to check the effective layout.
func (v *DiffView) SetSplit(enabled bool) error {
	st, err := v.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	if C.tidal_diff_set_split(st.ptr, flag(enabled)) != 1 {
		return ErrMemory
	}
	return nil
}

// PairedIndex returns the zero-based unified row opposite the current side
// of a split replacement. Other lines and unified views return ok=false.
func (v *DiffView) PairedIndex() (index int, ok bool, err error) {
	st, err := v.acquire()
	if err != nil {
		return 0, false, err
	}
	defer st.mu.Unlock()
	target := C.tidal_diff_paired_row(st.ptr)
	if target == 0 {
		return 0, false, nil
	}
	return int(target - 1), true, nil
}

// Row reads a zero-based unified row without changing the view. An index
// outside the patch returns ok=false and a nil error. Both strings remain
// valid after Close.
func (v *DiffView) Row(index int) (row DiffRow, ok bool, err error) {
	st, err := v.acquire()
	if err != nil {
		return DiffRow{}, false, err
	}
	defer st.mu.Unlock()
	if index < 0 || uint64(index) >= math.MaxUint32 {
		return DiffRow{}, false, nil
	}
	var raw C.tidal_diff_row
	switch C.tidal_diff_get_row(st.ptr, C.uint32_t(index)+1, &raw) {
	case 0:
		return DiffRow{}, false, nil
	case 1:
	default:
		return DiffRow{}, false, ErrABI
	}
	kind := DiffRowKind(raw.kind)
	if kind < DiffHeader || kind > DiffNote || raw.hunk == 0 || raw.hunk > 10000 ||
		raw.text_len > 8<<20 || raw.path_len > 8<<20 ||
		(raw.text_len != 0 && raw.text == nil) || (raw.path_len != 0 && raw.path == nil) {
		return DiffRow{}, false, ErrABI
	}
	// Copy both borrowed fields before another alias can close the view.
	text := C.GoStringN((*C.char)(unsafe.Pointer(raw.text)), C.int(raw.text_len))
	path := C.GoStringN((*C.char)(unsafe.Pointer(raw.path)), C.int(raw.path_len))
	if !utf8.ValidString(text) || !utf8.ValidString(path) {
		return DiffRow{}, false, ErrABI
	}
	return DiffRow{
		Index: index, Kind: kind, Text: text, Path: path, Hunk: int(raw.hunk) - 1,
		OldLine: uint32(raw.old_line), NewLine: uint32(raw.new_line),
	}, true, nil
}

// SelectRow selects a zero-based unified row and resets the highlight and
// horizontal offset. A row outside the patch returns false without moving.
func (v *DiffView) SelectRow(row int) (bool, error) {
	st, err := v.acquire()
	if err != nil {
		return false, err
	}
	defer st.mu.Unlock()
	if row < 0 || uint64(row) >= math.MaxUint32 {
		return false, nil
	}
	return C.tidal_diff_select_row(st.ptr, C.uint32_t(row)+1) == 1, nil
}

// SelectAt selects a row or Dusk overview group at absolute, zero-based grid
// coordinates. Redraw on true. It returns false before drawing or on a miss.
func (v *DiffView) SelectAt(x, y int) (bool, error) {
	st, err := v.acquire()
	if err != nil {
		return false, err
	}
	defer st.mu.Unlock()
	if x < 0 || y < 0 || x >= MaxAxis || y >= MaxAxis {
		return false, nil
	}
	return C.tidal_diff_select_at(st.ptr, C.uint32_t(x), C.uint32_t(y)) == 1, nil
}

// Find selects and highlights the next (or previous if backwards) matching
// context or changed line. It wraps once and uses Unicode simple case folding.
// Redraw even on a miss, including an empty query, which clears the highlight
// without moving. Invalid UTF-8 or a byte length beyond uint32 returns ErrRange.
func (v *DiffView) Find(query string, backwards bool) (bool, error) {
	st, err := v.acquire()
	if err != nil {
		return false, err
	}
	defer st.mu.Unlock()
	if uint64(len(query)) > math.MaxUint32 {
		return false, ErrRange
	}
	// The native view validates the query and borrows it only for this call.
	data := (*C.uint8_t)(unsafe.Pointer(unsafe.StringData(query)))
	n := C.tidal_diff_find(st.ptr, data, C.uint32_t(len(query)), flag(backwards))
	if n == math.MaxUint32 {
		return false, ErrRange
	}
	if n > 1 {
		return false, ErrABI
	}
	return n == 1, nil
}

// ClearMatch removes the search highlight without moving the selection or viewport.
func (v *DiffView) ClearMatch() error {
	st, err := v.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	C.tidal_diff_clear_match(st.ptr)
	return nil
}

// Info returns the patch counts, original unified row, hunk and viewport.
func (v *DiffView) Info() (DiffInfo, error) {
	st, err := v.acquire()
	if err != nil {
		return DiffInfo{}, err
	}
	defer st.mu.Unlock()
	var info C.tidal_diff_info
	if C.tidal_diff_get_info(st.ptr, &info) != 1 || info.selected > info.rows || info.hunk > info.hunks || info.split > 1 {
		return DiffInfo{}, ErrABI
	}
	out := DiffInfo{
		Files: int(info.files), Hunks: int(info.hunks), Additions: int(info.additions), Deletions: int(info.deletions), Rows: int(info.rows),
		Split: info.split == 1, Offset: int(info.offset),
	}
	if info.selected != 0 {
		out.Selected, out.HasSelection = int(info.selected)-1, true
	}
	if info.hunk != 0 {
		out.Hunk, out.HasHunk = int(info.hunk)-1, true
	}
	return out, nil
}

// Handle applies navigation and reports whether a redraw is needed.
// The host decides which keys switch layouts or close the view.
func (v *DiffView) Handle(e Event) (bool, error) {
	raw, err := encodeEvent(e)
	if err != nil {
		return false, err
	}
	st, err := v.acquire()
	if err != nil {
		return false, err
	}
	defer st.mu.Unlock()
	n := C.tidal_diff_event(st.ptr, &raw[0])
	if n == math.MaxUint32 {
		return false, ErrRange
	}
	if n > 1 {
		return false, ErrABI
	}
	return n == 1, nil
}

// Draw paints the patch into the clipped region and refits the viewport.
func (v *DiffView) Draw(s *Surface, area Rect, theme Theme) error {
	return v.draw(s, area, &theme)
}

// DrawDusk paints syntax colors, inline edits and a hunk overview. The first
// call builds the pairing index even when the layout is unified.
func (v *DiffView) DrawDusk(s *Surface, area Rect) error {
	return v.draw(s, area, nil)
}

func (v *DiffView) draw(s *Surface, area Rect, theme *Theme) error {
	if !area.valid() || (theme != nil && !theme.valid()) {
		return ErrRange
	}
	ds, err := v.acquire()
	if err != nil {
		return err
	}
	defer ds.mu.Unlock()
	st, err := s.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	r := area.native()
	if theme == nil {
		if C.tidal_diff_draw_dusk(ds.ptr, st.ptr, &r) != 1 {
			return ErrMemory
		}
		return nil
	}
	t := theme.native()
	if C.tidal_diff_draw(ds.ptr, st.ptr, &r, &t) != 1 {
		return ErrRange
	}
	return nil
}
