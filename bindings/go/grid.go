//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

/*
#include <tidal.h>

// Avoid boxing opaque handles on Go 1.20 on the redraw path.
static uint32_t go_grid_begin(void *grid, void *ctx, tidal_rect area,
        tidal_grid_frame *frame, tidal_grid_span *spans, uint32_t columns) {
    return tidal_grid_begin(grid, ctx, &area, frame, spans, columns);
}

static uint32_t go_grid_paint(void *grid, void *ctx, uint32_t ticket,
        const uint8_t *data, uint32_t length, const uint32_t *offsets,
        uint32_t count, const uint32_t *alignments, uint32_t focused, tidal_theme theme) {
    return tidal_grid_paint(grid, ctx, ticket, data, length, offsets, count,
                            alignments, focused, &theme);
}
*/
import "C"

import (
	"errors"
	"math"
	"sync"
	"unsafe"
)

const (
	MaxGridColumns = 256
	MaxGridBytes   = 16 << 20 // Total visible labels per Draw, including headers.
)

var (
	ErrGridClosed = errors.New("tidal: closed data grid")
	ErrGridBusy   = errors.New("tidal: data grid draw already in progress")
	ErrGridStale  = errors.New("tidal: data grid changed during draw")
)

// GridOrder describes the order applied by the host or requested by Handle.
type GridOrder uint32

const (
	GridUnsorted   GridOrder = C.TIDAL_GRID_UNSORTED
	GridAscending  GridOrder = C.TIDAL_GRID_ASCENDING
	GridDescending GridOrder = C.TIDAL_GRID_DESCENDING
)

// GridState is a snapshot. Row and Column identify the active cell.
// The selection covers [RowStart, RowEnd) × [ColumnStart, ColumnEnd).
// With no rows, both ranges are empty and Column still identifies a header.
type GridState struct {
	Rows, Columns, Frozen                    int
	Row, Column                              int
	RowStart, RowEnd, ColumnStart, ColumnEnd int
	SortColumn                               int // ignored when Order is GridUnsorted
	Order                                    GridOrder
	Dragging                                 bool
}

// GridKind describes how a data grid reacted to one event.
type GridKind uint32

const (
	GridIgnored  GridKind = C.TIDAL_GRID_IGNORED  // available to other controls
	GridHandled  GridKind = C.TIDAL_GRID_HANDLED  // consumed without a change
	GridChanged  GridKind = C.TIDAL_GRID_CHANGED  // redraw
	GridActivate GridKind = C.TIDAL_GRID_ACTIVATE // open Row, Column
	GridSort     GridKind = C.TIDAL_GRID_SORT     // apply Order to Column
	GridResized  GridKind = C.TIDAL_GRID_RESIZED  // Column now has Width, redraw
)

// GridResult carries the fields indicated by Kind.
type GridResult struct {
	Kind        GridKind
	Row, Column int
	Order       GridOrder
	Width       int
}

// DataGrid owns navigation, column widths and selection. The app owns the
// rows. Copies share a lifetime. Call Close after use. Keep complete frames,
// input and changes to the underlying records on one goroutine.
type DataGrid struct{ state *gridHandle }

type gridHandle struct {
	mu     sync.Mutex
	ptr    *C.tidal_grid
	state  C.tidal_grid_state
	cursor C.tidal_rect
	event  [6]C.uint32_t
	effect C.tidal_grid_effect
	batch  *gridBatch // nil while borrowed by Draw or WithLayout
}

type gridBatch struct {
	frame      C.tidal_grid_frame
	spans      []C.tidal_grid_span
	data       []byte
	offsets    []C.uint32_t
	alignments []C.uint32_t
	resizeID   uint64
}

// NewDataGrid copies 1..MaxGridColumns widths in cells (1..MaxAxis each,
// excluding separators). It pins the first frozen columns when space permits.
// rows must be in 0..2^32-1. The grid buffers only visible labels.
func NewDataGrid(rows int, widths []int, frozen int) (*DataGrid, error) {
	if C.tidal_version() != C.TIDAL_ABI_VERSION {
		return nil, ErrABI
	}
	n := len(widths)
	if uint64(rows) > math.MaxUint32 || n < 1 || n > MaxGridColumns || frozen < 0 || frozen > n {
		return nil, ErrRange
	}
	w := make([]C.uint32_t, n)
	for i, width := range widths {
		if width < 1 || width > MaxAxis {
			return nil, ErrRange
		}
		w[i] = C.uint32_t(width)
	}
	p := C.tidal_grid_create(C.uint32_t(rows), &w[0], C.uint32_t(n), C.uint32_t(frozen))
	if p == nil {
		return nil, ErrMemory
	}
	b := &gridBatch{spans: make([]C.tidal_grid_span, n)}
	return &DataGrid{state: &gridHandle{ptr: p, batch: b}}, nil
}

func (g *DataGrid) acquire() (*gridHandle, error) {
	if g == nil || g.state == nil {
		return nil, ErrGridClosed
	}
	st := g.state
	st.mu.Lock()
	if st.ptr == nil {
		st.mu.Unlock()
		return nil, ErrGridClosed
	}
	return st, nil
}

// Close releases the grid once across all copies.
func (g *DataGrid) Close() error {
	st, err := g.acquire()
	if err == nil {
		C.tidal_grid_destroy(st.ptr)
		st.ptr = nil
		st.batch = nil
		st.mu.Unlock()
	}
	return nil
}

// State returns the current navigation and sort state.
func (g *DataGrid) State() (GridState, error) {
	st, err := g.acquire()
	if err != nil {
		return GridState{}, err
	}
	defer st.mu.Unlock()
	if C.tidal_grid_get_state(st.ptr, &st.state) != 1 {
		return GridState{}, ErrABI
	}
	v := st.state
	return GridState{
		Rows: int(v.rows), Columns: int(v.columns), Frozen: int(v.frozen),
		Row: int(v.row), Column: int(v.column),
		RowStart: int(v.row_start), RowEnd: int(v.row_end), ColumnStart: int(v.column_start), ColumnEnd: int(v.column_end),
		SortColumn: int(v.sort_column), Order: GridOrder(v.order), Dragging: v.dragging != 0,
	}, nil
}

// CursorBounds returns the current cell's absolute, clipped rectangle in
// the last committed layout, excluding the separator. A hidden or off-screen
// cell, missing layout, pending draw or invalidated layout returns Rect{},
// false, nil. Redraw after a resize. This checks geometry only and cannot
// confirm that a terminal received the frame.
func (g *DataGrid) CursorBounds() (Rect, bool, error) {
	st, err := g.acquire()
	if err != nil {
		return Rect{}, false, err
	}
	defer st.mu.Unlock()
	if C.tidal_grid_cursor_bounds(st.ptr, &st.cursor) == 0 {
		return Rect{}, false, nil
	}
	return rectFrom(st.cursor), true, nil
}

// SetRows updates the count and invalidates pointer targets. Call this
// after replacing or reordering records even if their count stays the same.
func (g *DataGrid) SetRows(rows int) error {
	st, err := g.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	if uint64(rows) > math.MaxUint32 || C.tidal_grid_set_rows(st.ptr, C.uint32_t(rows)) != 1 {
		return ErrRange
	}
	return nil
}

// AppendRows grows the count when existing records keep their indices.
// It preserves selection, sorting and any drag. Pointer hits use the last
// painted geometry until the next draw. Adding zero is a no-op. Negative
// counts or a total above math.MaxUint32 return ErrRange without changes.
// For replacement or reordering, use SetRows instead.
func (g *DataGrid) AppendRows(additional int) error {
	st, err := g.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	if uint64(additional) > math.MaxUint32 || C.tidal_grid_append_rows(st.ptr, C.uint32_t(additional)) != 1 {
		return ErrRange
	}
	return nil
}

// CancelDrag rolls back an active selection, scrollbar or column drag
// and reports whether to redraw. Forward the event to Handle first,
// including a captured release, so a committed resize stays in effect.
// Cancel if the grid is still dragging after losing pointer capture.
func (g *DataGrid) CancelDrag() (bool, error) {
	st, err := g.acquire()
	if err != nil {
		return false, err
	}
	defer st.mu.Unlock()
	return C.tidal_grid_cancel_drag(st.ptr) != 0, nil
}

// Freeze pins up to n leading columns when space permits.
func (g *DataGrid) Freeze(n int) error {
	st, err := g.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	if !valid(n) || C.tidal_grid_freeze(st.ptr, C.uint32_t(n)) != 1 {
		return ErrRange
	}
	return nil
}

// Select moves to a zero-based cell. Set extend to keep the previous
// anchor. An empty grid or out-of-bounds cell returns ErrRange.
func (g *DataGrid) Select(row, column int, extend bool) error {
	st, err := g.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	if uint64(row) > math.MaxUint32 || !valid(column) || C.tidal_grid_select(st.ptr, C.uint32_t(row), C.uint32_t(column), flag(extend)) != 1 {
		return ErrRange
	}
	return nil
}

// SetSort updates the header marker after the app has sorted its records.
// GridUnsorted clears the marker and ignores column.
func (g *DataGrid) SetSort(column int, order GridOrder) error {
	st, err := g.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	if order == GridUnsorted {
		column = 0
	}
	if !valid(column) || C.tidal_grid_set_sort(st.ptr, C.uint32_t(column), C.uint32_t(order)) != 1 {
		return ErrRange
	}
	return nil
}

// Width returns the configured width before clipping, excluding the separator.
func (g *DataGrid) Width(column int) (int, error) {
	st, err := g.acquire()
	if err != nil {
		return 0, err
	}
	defer st.mu.Unlock()
	if !valid(column) {
		return 0, ErrRange
	}
	w := C.tidal_grid_width(st.ptr, C.uint32_t(column))
	if w == 0 {
		return 0, ErrRange
	}
	return int(w), nil
}

// SetWidth sets a column width in cells, excluding the separator.
func (g *DataGrid) SetWidth(column, width int) error {
	st, err := g.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	if !valid(column, width) || C.tidal_grid_set_width(st.ptr, C.uint32_t(column), C.uint32_t(width)) != 1 {
		return ErrRange
	}
	return nil
}

// Handle routes a decoded event. Pass absolute pointer coordinates and
// send motion and release throughout a drag. Enter works before the first
// layout. Once a layout starts, Enter waits for a successful commit with
// a visible cursor. After SetRows replaces painted records, move with the
// keyboard or redraw to restore activation. For actions requiring a visible
// cell, also check CursorBounds.
// The s key or a header click requests a sort without changing the marker.
func (g *DataGrid) Handle(e Event) (GridResult, error) {
	st, err := g.acquire()
	if err != nil {
		return GridResult{}, err
	}
	defer st.mu.Unlock()
	st.event, err = encodeEvent(e)
	if err != nil {
		return GridResult{}, err
	}
	kind := GridKind(C.tidal_grid_event(st.ptr, &st.event[0], &st.effect))
	out := GridResult{Kind: kind}
	switch kind {
	case GridIgnored, GridHandled, GridChanged:
	case GridActivate:
		out.Row, out.Column = int(st.effect.row), int(st.effect.column)
	case GridSort:
		out.Column, out.Order = int(st.effect.column), GridOrder(st.effect.value)
	case GridResized:
		out.Column, out.Width = int(st.effect.column), int(st.effect.value)
	default:
		return GridResult{}, ErrRange
	}
	return out, nil
}

// GridOptions styles a DataGrid. Zero values use DefaultTheme, left
// alignment and an unfocused selection.
type GridOptions struct {
	Alignments []Alignment // nil or one per logical column
	Theme      Theme
	Focused    bool
}

// Draw requests plain text for each visible body cell exactly once in
// row-major order, then paints the clipped grid in one batch. Give one
// header per logical column. Absolute row and column indices start at zero.
// The first callback error aborts the batch without painting or publishing
// pointer targets. Keep records, grid state and surface size stable until
// Draw returns. A nested Draw or WithLayout returns ErrGridBusy.
func (g *DataGrid) Draw(s *Surface, area Rect, headers []string, cell func(row, column int) (string, error), opts GridOptions) error {
	if opts.Theme == (Theme{}) {
		opts.Theme = DefaultTheme()
	}
	return g.render(s, area, &opts, func(b *gridBatch) error {
		n := len(b.spans)
		if cell == nil || len(headers) != n || !opts.Theme.valid() || (opts.Alignments != nil && len(opts.Alignments) != n) {
			return ErrRange
		}
		b.alignments = b.alignments[:0]
		for _, a := range opts.Alignments {
			if a > AlignRight {
				return ErrRange
			}
			b.alignments = append(b.alignments, C.uint32_t(a))
		}
		f := b.frame
		spans := b.spans[:f.count]
		b.data = b.data[:0]
		count := (int(f.header.h) + int(f.end) - int(f.first)) * len(spans)
		b.offsets = growBounded(b.offsets[:0], count+1, MaxCells+1)
		b.offsets = append(b.offsets, 0)
		if f.header.h != 0 {
			for _, span := range spans {
				if err := b.add(headers[span.column]); err != nil {
					return err
				}
			}
		}
		for row := int(f.first); row < int(f.end); row++ {
			for _, span := range spans {
				label, err := cell(row, int(span.column))
				if err != nil {
					return err
				}
				if err := b.add(label); err != nil {
					return err
				}
			}
		}
		return nil
	})
}

func (b *gridBatch) add(label string) error {
	if len(label) > MaxGridBytes-len(b.data) {
		return ErrRange
	}
	b.data = growBounded(b.data, len(b.data)+len(label), MaxGridBytes)
	b.data = append(b.data, label...)
	b.offsets = append(b.offsets, C.uint32_t(len(b.data)))
	return nil
}

// GridSpan is the visible portion of one logical column. X and Separator
// are absolute. Separator is -1 when absent and excluded from Width.
type GridSpan struct {
	Column, X, Width, Separator int
}

// GridFrame contains the clipped geometry for a custom painter. Body row
// i in [First, End) starts at Body.Y+i-First. Body may include blank rows.
// Frozen counts the leading columns that actually fit pinned. Spans are in
// display order. All coordinates are absolute. The caller may keep the frame.
type GridFrame struct {
	First, End, Frozen         int
	Header, Body, Track, Thumb Rect
	Spans                      []GridSpan
}

// WithLayout calls paint once, even for an empty area. Paint custom content
// on s and return nil to publish the grid's pointer targets. Errors abandon
// the layout but do not roll back custom drawing. As with Draw, keep the
// grid and surface size stable while painting.
func (g *DataGrid) WithLayout(s *Surface, area Rect, paint func(GridFrame) error) error {
	return g.render(s, area, nil, func(b *gridBatch) error {
		if paint == nil {
			return ErrRange
		}
		f := b.frame
		spans := make([]GridSpan, f.count)
		for i, v := range b.spans[:f.count] {
			separator := int(v.separator)
			if v.separator == math.MaxUint32 {
				separator = -1
			}
			spans[i] = GridSpan{Column: int(v.column), X: int(v.x), Width: int(v.width), Separator: separator}
		}
		return paint(GridFrame{
			First: int(f.first), End: int(f.end), Frozen: int(f.frozen), Spans: spans,
			Header: rectFrom(f.header), Body: rectFrom(f.body), Track: rectFrom(f.track), Thumb: rectFrom(f.thumb),
		})
	})
}

// Reserve the reusable batch while holding the grid and surface locks.
// No C pointers are borrowed across a callback.
func (g *DataGrid) begin(s *Surface, area Rect) (*gridHandle, *state, *gridBatch, error) {
	st, err := g.acquire()
	if err != nil {
		return nil, nil, nil, err
	}
	defer st.mu.Unlock()
	if st.batch == nil {
		return nil, nil, nil, ErrGridBusy
	}
	sc, err := s.acquire()
	if err != nil {
		return nil, nil, nil, err
	}
	defer sc.mu.Unlock()
	b := st.batch
	if !area.valid() || C.go_grid_begin(unsafe.Pointer(st.ptr), unsafe.Pointer(sc.ptr), area.native(), &b.frame, &b.spans[0], C.uint32_t(len(b.spans))) != 1 {
		return nil, nil, nil, ErrRange
	}
	b.resizeID = sc.resizeID
	st.batch = nil
	return st, sc, b, nil
}

func (g *DataGrid) render(s *Surface, area Rect, opts *GridOptions, prepare func(*gridBatch) error) error {
	st, sc, b, err := g.begin(s, area)
	if err != nil {
		return err
	}
	defer func() {
		st.mu.Lock()
		if st.ptr != nil {
			st.batch = b
		}
		st.mu.Unlock()
	}()
	if err := prepare(b); err != nil {
		return err
	}

	// Recheck the original handles and surface layout. The native
	// ticket also expires on grid mutations.
	st.mu.Lock()
	defer st.mu.Unlock()
	if st.ptr == nil {
		return ErrGridClosed
	}
	sc.mu.Lock()
	defer sc.mu.Unlock()
	if sc.ptr == nil {
		return ErrClosed
	}
	if sc.resizeID != b.resizeID || st != g.state || sc != s.state {
		return ErrGridStale
	}
	if opts == nil {
		if C.tidal_grid_commit(st.ptr, b.frame.ticket) != 1 {
			return ErrGridStale
		}
		return nil
	}
	var align *C.uint32_t
	if len(b.alignments) > 0 {
		align = &b.alignments[0]
	}
	if C.go_grid_paint(unsafe.Pointer(st.ptr), unsafe.Pointer(sc.ptr), b.frame.ticket,
		(*C.uint8_t)(unsafe.Pointer(unsafe.SliceData(b.data))), C.uint32_t(len(b.data)),
		&b.offsets[0], C.uint32_t(len(b.offsets)-1), align, flag(opts.Focused), opts.Theme.native()) != 1 {
		return ErrGridStale
	}
	return nil
}
