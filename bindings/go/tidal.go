//go:build cgo && (linux || darwin || (windows && amd64))

// Package tidal draws terminal cells through Tidal Kit's native C ABI.
// Use Run for an interactive App with terminal I/O and cleanup, or manage a Surface yourself.
// Create a Surface with New and defer Close. All coordinates start at 0.
package tidal

/*
#include <tidal.h>
#include <stddef.h>

// Keep the opaque handle unboxed on Go 1.20. A frame borrows the native
// buffer under state.mu and requires only one cgo call, even on repaint.
static uint32_t go_batch(void *ctx, const uint8_t *records, uint32_t count,
                         const uint8_t *text, uint32_t len) {
    return tidal_batch(ctx, records, count, text, len);
}
typedef struct { const uint8_t *data; uint32_t len; } go_render_result;
static go_render_result go_output(void *ctx, uint32_t n) {
    go_render_result frame = { n && n != TIDAL_RENDER_ERROR ? tidal_output(ctx) : NULL, n };
    return frame;
}
static go_render_result go_render(void *ctx, int relative) {
    return go_output(ctx, relative ? tidal_render_inline(ctx) : tidal_render(ctx));
}
static go_render_result go_render_live(void *ctx, uint32_t action, uint32_t plain,
                                       const char *text, uint32_t len) {
    return go_output(ctx, tidal_render_live(ctx, action, plain, text, len));
}
*/
import "C"

import (
	"errors"
	"io"
	"math"
	"sync"
	"unicode/utf8"
	"unsafe"
)

const (
	MaxAxis  = 8192
	MaxCells = 1 << 20
	MaxText  = 1 << 20
)

var (
	ErrABI    = errors.New("tidal: incompatible native ABI")
	ErrSize   = errors.New("tidal: invalid grid size")
	ErrClosed = errors.New("tidal: closed surface")
	ErrMemory = errors.New("tidal: allocation failed")
	ErrRender = errors.New("tidal: render failed")
	ErrRange  = errors.New("tidal: invalid coordinate, style, mode, text size or drawing argument")
)

type Color uint32 // 0xRRGGBB
type Attrs uint32

const (
	Bold Attrs = 1 << iota
	Dim
	Italic
	Underline
	Reverse
	Strike
)

type Mode uint32

const (
	RGB Mode = iota
	Indexed
	Mono
)

// TerminalMode reads the color hints used by Run and Pick. It does not
// acquire a terminal. New offscreen surfaces start in RGB until SetMode.
func TerminalMode() Mode { return Mode(C.tidal_terminal_mode()) }

type Style struct {
	FG, BG Color
	Attrs  Attrs
}

func (s Style) valid() bool {
	return s.FG <= 0xffffff && s.BG <= 0xffffff && s.Attrs <= 63
}

func validSize(w, h int) bool {
	return w > 0 && h > 0 && w <= MaxAxis && h <= MaxAxis && w*h <= MaxCells
}

func valid(nums ...int) bool {
	for _, n := range nums {
		if n < 0 || uint64(n) > 0x7fffffff {
			return false
		}
	}
	return true
}

// Surface wraps one native context. Copies share its lifetime and mutex.
// Calls are serialized. Use one goroutine per frame for deterministic order.
type Surface struct {
	state  *state
	viewID uint64 // Only the private Surface in a Canvas is tied to one grid size.
}

type state struct {
	mu        sync.Mutex
	batch     batchBuffers
	ptr       *C.tidal_ctx
	w, h      int
	resizeID  uint64     // Invalidate layouts even after a resize back to the original size.
	testFrame *testFrame // Only set during a TestScreen draw.
}

// New allocates two cell grids and a retained native output buffer.
func New(width, height int) (*Surface, error) {
	if !validSize(width, height) {
		return nil, ErrSize
	}
	if C.tidal_version() != C.TIDAL_ABI_VERSION {
		return nil, ErrABI
	}
	ptr := C.tidal_create(C.uint32_t(width), C.uint32_t(height))
	if ptr == nil {
		return nil, ErrMemory
	}
	return &Surface{state: &state{ptr: ptr, w: width, h: height, resizeID: 1}}, nil
}

func (s *Surface) acquire() (*state, error) {
	if s == nil || s.state == nil {
		return nil, ErrClosed
	}
	st := s.state
	st.mu.Lock()
	if st.ptr == nil || (s.viewID != 0 && s.viewID != st.resizeID) {
		st.mu.Unlock()
		return nil, ErrClosed
	}
	return st, nil
}

// Close releases the native allocation exactly once, including across aliases.
func (s *Surface) Close() error {
	st, err := s.acquire()
	if err == nil {
		C.tidal_destroy(st.ptr)
		st.batch = batchBuffers{}
		st.ptr = nil
		st.mu.Unlock()
	}
	return nil
}

// Size returns zeroes for closed or uninitialized surfaces.
func (s *Surface) Size() (width, height int) {
	st, err := s.acquire()
	if err != nil {
		return 0, 0
	}
	defer st.mu.Unlock()
	return st.w, st.h
}

// Resize starts with a blank grid if dimensions change. On failure the old
// surface remains valid. Recompute any cached layout on a size change.
func (s *Surface) Resize(width, height int) error {
	if !validSize(width, height) {
		return ErrSize
	}
	st, err := s.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	if width == st.w && height == st.h {
		return nil
	}
	if C.tidal_resize(st.ptr, C.uint32_t(width), C.uint32_t(height)) == 0 {
		return ErrMemory
	}
	st.w, st.h = width, height
	st.resizeID++
	return nil
}

func (s *Surface) SetMode(mode Mode) error {
	st, err := s.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	if C.tidal_set_mode(st.ptr, C.uint32_t(mode)) == 0 {
		return ErrRange
	}
	return nil
}

func (s *Surface) Clear(bg Color) error {
	if bg > 0xffffff {
		return ErrRange
	}
	st, err := s.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	C.tidal_clear(st.ptr, C.uint32_t(bg))
	return nil
}

// Width measures a single line with the same Unicode rules as Text.
func Width(text string) (int, error) {
	if len(text) > MaxText {
		return 0, ErrRange
	}
	// The C ABI consumes the supplied string during this call and never retains it.
	n := C.tidal_width((*C.char)(unsafe.Pointer(unsafe.StringData(text))), C.uint32_t(len(text)))
	return int(n), nil
}

// Graphemes splits up to MaxText bytes into Unicode 17 extended grapheme
// clusters (UAX #29). Each malformed UTF-8 byte stands alone. The returned
// substrings share text's storage. Use Width for terminal columns instead
// of counting editing units.
func Graphemes(text string) ([]string, error) {
	if len(text) > MaxText {
		return nil, ErrRange
	}
	if len(text) == 0 {
		return []string{}, nil
	}
	// At most one cluster per byte, so even malformed input fits in one pass.
	ends := make([]C.uint32_t, len(text))
	size := C.uint32_t(len(text))
	n := C.tidal_grapheme_ends((*C.char)(unsafe.Pointer(unsafe.StringData(text))), size, &ends[0], size)
	if n == 0 || n > size || ends[n-1] != size {
		return nil, ErrABI
	}
	clusters := make([]string, n)
	var start C.uint32_t
	for i, end := range ends[:n] {
		if end <= start || end > size {
			return nil, ErrABI
		}
		clusters[i] = text[start:end]
		start = end
	}
	return clusters, nil
}

// FittedWidth measures the longest prefix fitting in maxColumns cells
// using TextN's Unicode rules. It never splits a glyph or adds an ellipsis.
// For example, FittedWidth("A海", 2) returns 1.
func FittedWidth(text string, maxColumns int) (int, error) {
	if !valid(maxColumns) || len(text) > MaxText {
		return 0, ErrRange
	}
	n := C.tidal_fitted_width((*C.char)(unsafe.Pointer(unsafe.StringData(text))),
		C.uint32_t(len(text)), C.uint32_t(maxColumns))
	return int(n), nil
}

// TextFit describes a prefix ending at both a grapheme and a display glyph boundary.
type TextFit struct {
	Prefix  string // Shares the original string's bytes.
	Cells   int    // Width of Prefix alone.
	Clipped bool   // True if any input was omitted.
}

// FitText fits a single line of up to MaxText bytes in limit columns.
// Each malformed byte stands alone. Set reserveEllipsis to leave one cell
// for a marker only on overflow. Draw it separately if Clipped and limit > 0.
func FitText(text string, limit int, reserveEllipsis bool) (TextFit, error) {
	if uint64(limit) > math.MaxUint32 || len(text) > MaxText {
		return TextFit{}, ErrRange
	}
	var fit C.tidal_text_fit
	size := C.uint32_t(len(text))
	ok := C.tidal_fit_text((*C.char)(unsafe.Pointer(unsafe.StringData(text))),
		size, C.uint32_t(limit), flag(reserveEllipsis), &fit)
	if ok != 1 || fit.bytes > size || fit.cells > C.uint32_t(limit) {
		return TextFit{}, ErrABI
	}
	return TextFit{Prefix: text[:fit.bytes], Cells: int(fit.cells), Clipped: fit.bytes < size}, nil
}

// Text draws a single line and returns the number of cells actually written.
func (s *Surface) Text(x, y int, text string, style Style) (int, error) {
	return s.TextN(x, y, MaxAxis, text, style)
}

// TextN clips to maxColumns cells and the right edge. It accepts arbitrary
// bytes, including embedded NULs. The core replaces invalid UTF-8 and controls.
func (s *Surface) TextN(x, y, maxColumns int, text string, style Style) (int, error) {
	if !valid(x, y, maxColumns) || !style.valid() || len(text) > MaxText {
		return 0, ErrRange
	}
	st, err := s.acquire()
	if err != nil {
		return 0, err
	}
	defer st.mu.Unlock()
	n := C.tidal_text(st.ptr, C.uint32_t(x), C.uint32_t(y), C.uint32_t(maxColumns),
		(*C.char)(unsafe.Pointer(unsafe.StringData(text))), C.uint32_t(len(text)),
		C.uint32_t(style.FG), C.uint32_t(style.BG), C.uint32_t(style.Attrs))
	return int(n), nil
}

func (s *Surface) Fill(x, y, width, height int, ch rune, style Style) error {
	if !valid(x, y, width, height) || !style.valid() || !utf8.ValidRune(ch) {
		return ErrRange
	}
	st, err := s.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	C.tidal_fill(st.ptr, C.uint32_t(x), C.uint32_t(y), C.uint32_t(width), C.uint32_t(height),
		C.uint32_t(ch), C.uint32_t(style.FG), C.uint32_t(style.BG), C.uint32_t(style.Attrs))
	return nil
}

func (s *Surface) Panel(x, y, width, height int, border, bg Color) error {
	if !valid(x, y, width, height) || border > 0xffffff || bg > 0xffffff {
		return ErrRange
	}
	st, err := s.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	C.tidal_panel(st.ptr, C.uint32_t(x), C.uint32_t(y), C.uint32_t(width), C.uint32_t(height),
		C.uint32_t(border), C.uint32_t(bg))
	return nil
}

// Line uses Braille coordinates (2 horizontal, 4 vertical dots per cell).
func (s *Surface) Line(x0, y0, x1, y1 int, fg Color) error {
	if !valid(x0, y0, x1, y1) || fg > 0xffffff {
		return ErrRange
	}
	st, err := s.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	C.tidal_line(st.ptr, C.uint32_t(x0), C.uint32_t(y0), C.uint32_t(x1), C.uint32_t(y1), C.uint32_t(fg))
	return nil
}

// Progress accepts a finite fraction in [0, 1].
func (s *Surface) Progress(x, y, width int, value float64, fg, bg Color) error {
	if !valid(x, y, width) || fg > 0xffffff || bg > 0xffffff || math.IsNaN(value) || value < 0 || value > 1 {
		return ErrRange
	}
	st, err := s.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	C.tidal_progress(st.ptr, C.uint32_t(x), C.uint32_t(y), C.uint32_t(width),
		C.uint32_t(math.Round(value*1000)), C.uint32_t(fg), C.uint32_t(bg))
	return nil
}

// Invalidate requests a full repaint, e.g. after dropping a rendered frame.
func (s *Surface) Invalidate() error {
	st, err := s.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	C.tidal_invalidate(st.ptr)
	return nil
}

// SVGOptions controls SVG snapshots from a Surface or TestScreen.
type SVGOptions struct {
	// VectorDots draws Braille dots as circles instead of font glyphs.
	VectorDots bool
}

// Snapshot copies the current grid as plain UTF-8, preserving spaces and
// separating rows with LF. It previews images as cells without consuming
// queued graphics or changing the next ANSI diff.
func (s *Surface) Snapshot() (string, error) {
	return s.snapshot(nil)
}

// SnapshotSVG exports an owned SVG in the active color mode, at 10 × 20
// units per cell. The viewer supplies text fonts. As with Snapshot, queued
// graphics and the next ANSI diff are preserved. Output over 64 MiB returns
// ErrRender.
func (s *Surface) SnapshotSVG(options SVGOptions) (string, error) {
	return s.snapshot(&options)
}

func (s *Surface) snapshot(svg *SVGOptions) (string, error) {
	st, err := s.acquire()
	if err != nil {
		return "", err
	}
	defer st.mu.Unlock()
	// Keep the grid locked across the size query and the copy. Plain text
	// allows ten UTF-8 scalars per cell and one LF between adjacent rows.
	limit := C.uint32_t(st.w*st.h*40 + st.h - 1)
	if svg != nil {
		limit = 64 << 20
	}
	read := func(out *C.uint8_t, capacity C.uint32_t) C.uint32_t {
		if svg != nil {
			return C.tidal_snapshot_svg(st.ptr, flag(svg.VectorDots), out, capacity)
		}
		return C.tidal_snapshot(st.ptr, out, capacity)
	}
	n := read(nil, 0)
	if n == 0 || n > limit {
		return "", ErrRender
	}
	data := make([]byte, int(n))
	if read((*C.uint8_t)(&data[0]), n) != n || !utf8.Valid(data) {
		return "", ErrRender
	}
	// The native call retains no pointer. This string takes sole ownership
	// of the Go buffer so even a large export needs no second full copy.
	return unsafe.String(&data[0], len(data)), nil
}

// Render commits the diff and returns Go-owned ANSI bytes. The slice remains
// valid after rendering again, resizing and closing. An unchanged frame is nil.
func (s *Surface) Render() ([]byte, error) {
	return s.render(false)
}

// RenderInline returns owned relative VT output for a prompt on a fresh
// line. Disable wrapping and reserve the display from that line down.
// A complete frame returns to the first row. For managed apps, use
// TerminalOptions.InlineRows.
func (s *Surface) RenderInline() ([]byte, error) {
	return s.render(true)
}

// LiveStream selects a standard stream for output-only status.
type LiveStream uint32

const (
	LiveStdout LiveStream = C.TIDAL_LIVE_STDOUT
	LiveStderr LiveStream = C.TIDAL_LIVE_STDERR
)

// LiveSize reports usable VT output dimensions with one column already
// reserved for wrapping. Recheck before each refresh and clamp to grid limits.
// Use plain output when ok is false, including pipes, unknown sizes, TERM=dumb
// and Windows consoles without VT processing. This checks only the selected
// stream and changes no terminal modes.
func LiveSize(stream LiveStream) (cols, rows int, ok bool) {
	var wh [2]C.uint32_t
	if C.tidal_live_size(C.uint32_t(stream), &wh[0]) == 0 {
		return 0, 0, false
	}
	return int(wh[0]), int(wh[1]), true
}

// LiveAction selects one output-only status operation.
type LiveAction uint32

const (
	LiveUpdate LiveAction = C.TIDAL_LIVE_UPDATE // Paint the current grid or its changes.
	LiveLog    LiveAction = C.TIDAL_LIVE_LOG    // Append one line above any active block.
	LiveFinish LiveAction = C.TIDAL_LIVE_FINISH // Commit the grid and move to a fresh line.
	LiveClear  LiveAction = C.TIDAL_LIVE_CLEAR  // Erase the active block.
)

// LiveFrame describes a status operation. The zero value updates a VT terminal.
type LiveFrame struct {
	Action LiveAction
	Text   string // LiveLog only, up to MaxText bytes. Controls and invalid UTF-8 are replaced.
	Plain  bool   // Emit only logs and final rows, each followed by LF, without ANSI.
}

// RenderLive commits a status operation and returns Go-owned bytes without
// opening a terminal. Use one ordered stream. For VT output start on a fresh
// line, reserve the display below it, fit the visible rows and leave the last
// column unused. End with LiveClear or LiveFinish. Plain output leaves VT
// state untouched and trims trailing ASCII spaces from final rows.
func (s *Surface) RenderLive(f LiveFrame) ([]byte, error) {
	if f.Action > LiveClear || len(f.Text) > MaxText || (f.Action != LiveLog && f.Text != "") {
		return nil, ErrRange
	}
	st, err := s.acquire()
	if err != nil {
		return nil, err
	}
	defer st.mu.Unlock()
	// The native call consumes the string synchronously and retains no pointer.
	frame := C.go_render_live(unsafe.Pointer(st.ptr), C.uint32_t(f.Action), flag(f.Plain),
		(*C.char)(unsafe.Pointer(unsafe.StringData(f.Text))), C.uint32_t(len(f.Text)))
	var out []byte
	_, err = st.copyFrame(frame, &out)
	return out, err
}

func (s *Surface) render(inline bool) ([]byte, error) {
	var frame []byte
	_, err := s.commit(inline, &frame)
	return frame, err
}

// commit copies the native output only if requested. TestScreen needs just
// the byte count. Writers receive owned bytes after we release the lock.
func (s *Surface) commit(inline bool, out *[]byte) (int, error) {
	st, err := s.acquire()
	if err != nil {
		return 0, err
	}
	defer st.mu.Unlock()
	var relative C.int
	if inline {
		relative = 1
	}
	return st.copyFrame(C.go_render(unsafe.Pointer(st.ptr), relative), out)
}

// The caller holds st.mu until the borrowed output has been copied.
func (st *state) copyFrame(frame C.go_render_result, out *[]byte) (int, error) {
	if frame.len == 0 {
		return 0, nil
	}
	if frame.len > 0x7fffffff || frame.data == nil {
		C.tidal_invalidate(st.ptr)
		return 0, ErrRender
	}
	if out != nil {
		*out = C.GoBytes(unsafe.Pointer(frame.data), C.int(frame.len))
	}
	return int(frame.len), nil
}

// Present writes one frame to w. On error or short write the next call will
// repaint the full screen. If buffering, flush the writer yourself.
func (s *Surface) Present(w io.Writer) error {
	frame, err := s.Render()
	return s.writeFrame(w, frame, err)
}

// PresentInline writes one frame as in RenderInline, without flushing w.
// If a write fails, restore a fresh starting line before retrying.
func (s *Surface) PresentInline(w io.Writer) error {
	frame, err := s.RenderInline()
	return s.writeFrame(w, frame, err)
}

// PresentLive writes RenderLive output without flushing. A write failure
// invalidates the diff. If your flush fails, call Invalidate. Restart VT
// output on a fresh line after either error.
func (s *Surface) PresentLive(w io.Writer, f LiveFrame) error {
	frame, err := s.RenderLive(f)
	return s.writeFrame(w, frame, err)
}

func (s *Surface) writeFrame(w io.Writer, frame []byte, err error) error {
	if err != nil || len(frame) == 0 {
		return err
	}
	n, err := w.Write(frame)
	if err == nil && n != len(frame) {
		err = io.ErrShortWrite
	}
	if err != nil {
		_ = s.Invalidate()
	}
	return err
}

// Batch submits up to 16,384 commands and MaxText bytes of text in one cgo
// call. The surface reuses bounded buffers and wipes them before returning.
// Invalid or excessive batches draw nothing. Use direct methods for small edits.
func (s *Surface) Batch(records []Command) error {
	st, err := s.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	if len(records) == 0 {
		return nil
	}
	defer st.batch.reset()
	if err := st.batch.encode(records); err != nil {
		return err
	}
	table, text := st.batch.table, st.batch.text
	ok := C.go_batch(unsafe.Pointer(st.ptr), (*C.uint8_t)(unsafe.Pointer(unsafe.SliceData(table))),
		C.uint32_t(len(records)), (*C.uint8_t)(unsafe.Pointer(unsafe.SliceData(text))),
		C.uint32_t(len(text)))
	if ok == 0 {
		return ErrRange
	}
	return nil
}
