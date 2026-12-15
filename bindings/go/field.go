//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

/*
#include <tidal.h>

// Accept the opaque handle as void * to avoid boxing it per paste byte on Go 1.20.
static uint32_t go_field_event(void *handle, const uint32_t words[6]) {
    return tidal_field_event(handle, words);
}

// Pass the rectangle and theme by value instead of allocating per draw.
// As in go_measure_image, void * avoids boxing opaque handles on Go 1.20.
static uint32_t go_field_draw(void *field, void *ctx, tidal_rect area,
                              const uint8_t *placeholder, uint32_t length,
                              uint32_t focused, tidal_theme theme) {
    return tidal_field_draw(field, ctx, &area, placeholder, length, focused, &theme);
}

static uint32_t go_field_draw_styled(void *field, void *ctx, tidal_rect area,
        const uint8_t *placeholder, uint32_t length, tidal_system sys,
        const tidal_part_patch *styles, uint32_t state) {
    sys.styles = styles;
    return tidal_field_draw_styled(field, ctx, &area, placeholder, length, &sys, state);
}
*/
import "C"

import (
	"errors"
	"math"
	"sync"
	"unicode/utf8"
	"unsafe"
)

const MaxFieldBytes = 65536

// ErrFieldClosed reports use of a closed or uninitialized Field.
var ErrFieldClosed = errors.New("tidal: closed field")

// Field owns an editable single line. Copies share one lock and lifetime.
// Call Close after use. Route input and draw complete frames on one goroutine.
type Field struct{ state *fieldHandle }

type fieldHandle struct {
	mu    sync.Mutex
	ptr   *C.tidal_field
	limit int
	buf   []byte
	// Reuse pointer-free C arguments under mu, including for paste bytes.
	event [6]C.uint32_t
	words [4]C.uint32_t
}

// NewField copies text and places the cursor at its end. maxBytes must be
// 1..MaxFieldBytes. Single-line input rejects invalid UTF-8, tabs, newlines,
// terminal controls and directional overrides. A failed native create
// returns ErrRange, including when native storage is unavailable.
func NewField(text string, maxBytes int) (*Field, error) {
	if C.tidal_version() != C.TIDAL_ABI_VERSION {
		return nil, ErrABI
	}
	if maxBytes < 1 || maxBytes > MaxFieldBytes || len(text) > maxBytes {
		return nil, ErrRange
	}
	ptr := C.tidal_field_create((*C.uint8_t)(unsafe.Pointer(unsafe.StringData(text))), C.uint32_t(len(text)), C.uint32_t(maxBytes))
	if ptr == nil {
		return nil, ErrRange
	}
	return &Field{state: &fieldHandle{ptr: ptr, limit: maxBytes}}, nil
}

func (f *Field) acquire() (*fieldHandle, error) {
	if f == nil || f.state == nil {
		return nil, ErrFieldClosed
	}
	st := f.state
	st.mu.Lock()
	if st.ptr == nil {
		st.mu.Unlock()
		return nil, ErrFieldClosed
	}
	return st, nil
}

// Close releases the field once across all copies.
func (f *Field) Close() error {
	st, err := f.acquire()
	if err == nil {
		C.tidal_field_destroy(st.ptr)
		st.ptr = nil
		st.buf = nil
		st.mu.Unlock()
	}
	return nil
}

// Send even oversized edits through native rejection so Enter cannot submit
// an old value. One byte beyond the limit suffices and always fits uint32.
func (st *fieldHandle) input(text string) (*C.uint8_t, C.uint32_t) {
	n := len(text)
	if n > st.limit {
		n = st.limit + 1
	}
	return (*C.uint8_t)(unsafe.Pointer(unsafe.StringData(text))), C.uint32_t(n)
}

// Set replaces the value and moves the cursor to the end. A rejected
// replacement returns ErrRange, preserving text and selection but blocking
// submission until another edit succeeds, Set succeeds or Esc is pressed.
func (f *Field) Set(text string) error {
	st, err := f.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	p, n := st.input(text)
	if C.tidal_field_set(st.ptr, p, n) != 1 {
		return ErrRange
	}
	return nil
}

// Insert replaces the selection or inserts at the cursor in a single edit.
// It returns FieldEdited, FieldIgnored (empty input) or FieldRejected.
func (f *Field) Insert(text string) (FieldKind, error) {
	st, err := f.acquire()
	if err != nil {
		return FieldIgnored, err
	}
	defer st.mu.Unlock()
	p, n := st.input(text)
	return fieldKind(C.tidal_field_insert(st.ptr, p, n))
}

// SelectBytes sets the anchor and active cursor at UTF-8 byte offsets.
// Either direction is valid. A nonempty range expands to whole extended
// grapheme clusters. Equal offsets snap left to a cluster boundary.
// An out-of-range offset or one inside a UTF-8 encoding returns ErrRange
// without moving the cursor. A successful selection ends a drag and rejects
// an unfinished paste. It does not clear a previous rejection.
func (f *Field) SelectBytes(anchor, cursor int) error {
	st, err := f.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	if !valid(anchor, cursor) || C.tidal_field_select(st.ptr, C.uint32_t(anchor), C.uint32_t(cursor)) != 1 {
		return ErrRange
	}
	return nil
}

// Revision returns a token for this live field without copying its text.
// Successful edits and Set change the token, even when restoring a prior
// value. Movement, selection and rejected edits leave it unchanged.
//
// For delayed validation, read Submission and Revision together on the UI
// goroutine. Send the worker only the copied value and token. On the same UI
// goroutine, apply the result only if the token still matches and Submission
// still allows it. Separate calls do not form an atomic snapshot.
func (f *Field) Revision() (uint64, error) {
	st, err := f.acquire()
	if err != nil {
		return 0, err
	}
	defer st.mu.Unlock()
	return uint64(C.tidal_field_revision(st.ptr)), nil
}

// Submission returns a Go-owned copy of the value Enter could submit.
// A pending paste or unresolved rejection returns ("", false, nil).
// An accepted empty value returns ("", true, nil). This check does not
// interrupt a paste or change the selection. Apply app validation separately.
func (f *Field) Submission() (text string, ok bool, err error) {
	st, err := f.acquire()
	if err != nil {
		return "", false, err
	}
	defer st.mu.Unlock()
	switch C.tidal_field_can_submit(st.ptr) {
	case 0:
		return "", false, nil
	case 1:
		text, err = st.copyText(false)
		return text, err == nil, err
	default:
		return "", false, ErrABI
	}
}

// CancelPaste rejects an unfinished paste, preserving the text and selection.
// Call it if a focus change prevents the field from receiving PasteEnd.
// Without an active paste the field is unchanged.
func (f *Field) CancelPaste() error {
	st, err := f.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	C.tidal_field_cancel_paste(st.ptr)
	return nil
}

// Text returns a Go-owned copy of the current value, even after rejection.
// Use Submission to check whether a Save action can accept it.
func (f *Field) Text() (string, error) { return f.readText(false) }

// SelectedText copies the selected text in document order, or returns
// an empty string if there is no selection.
func (f *Field) SelectedText() (string, error) { return f.readText(true) }

func (f *Field) readText(selected bool) (string, error) {
	st, err := f.acquire()
	if err != nil {
		return "", err
	}
	defer st.mu.Unlock()
	return st.copyText(selected)
}

// The caller holds st.mu across both the submission check and the copy.
func (st *fieldHandle) copyText(selected bool) (string, error) {
	if st.buf == nil {
		st.buf = make([]byte, st.limit)
	}
	out, capacity := (*C.uint8_t)(&st.buf[0]), C.uint32_t(st.limit)
	var n C.uint32_t
	if selected {
		n = C.tidal_field_selected(st.ptr, out, capacity)
	} else {
		n = C.tidal_field_text(st.ptr, out, capacity)
	}
	if n > C.uint32_t(st.limit) || !utf8.Valid(st.buf[:n]) {
		return "", ErrABI
	}
	return string(st.buf[:n]), nil
}

// FieldState uses UTF-8 byte offsets, with an ordered half-open selection.
// Rejected means the last attempted edit failed and Enter cannot submit.
type FieldState struct {
	Cursor                       int
	SelectionStart, SelectionEnd int
	Rejected                     bool
}

// State returns the cursor, selection and rejection flag.
func (f *Field) State() (FieldState, error) {
	st, err := f.acquire()
	if err != nil {
		return FieldState{}, err
	}
	defer st.mu.Unlock()
	if C.tidal_field_state(st.ptr, &st.words[0]) != 1 {
		return FieldState{}, ErrABI
	}
	return FieldState{
		Cursor:         int(st.words[0]),
		SelectionStart: int(st.words[1]), SelectionEnd: int(st.words[2]),
		Rejected: st.words[3] != 0,
	}, nil
}

// FieldKind describes the field's response to an event or insertion.
type FieldKind uint32

const (
	FieldIgnored   FieldKind = C.TIDAL_FIELD_IGNORED
	FieldMoved     FieldKind = C.TIDAL_FIELD_MOVED
	FieldEdited    FieldKind = C.TIDAL_FIELD_EDITED
	FieldRejected  FieldKind = C.TIDAL_FIELD_REJECTED
	FieldSubmitted FieldKind = C.TIDAL_FIELD_SUBMITTED
	FieldCancelled FieldKind = C.TIDAL_FIELD_CANCELLED
)

func fieldKind(n C.uint32_t) (FieldKind, error) {
	if n == math.MaxUint32 {
		return FieldIgnored, ErrRange
	}
	if n > C.TIDAL_FIELD_CANCELLED {
		return FieldIgnored, ErrABI
	}
	return FieldKind(n), nil
}

// Handle accepts one normalized event with absolute mouse coordinates.
// Deliver the entire bracketed paste in order, including its end. Only
// FieldSubmitted authorizes accepting the value from a key event.
// For an external action, use Submission. Esc returns FieldCancelled
// and clears rejection without clearing text. Other shortcuts stay with the app.
func (f *Field) Handle(e Event) (FieldKind, error) {
	event, err := encodeEvent(e)
	if err != nil {
		return FieldIgnored, err
	}
	st, err := f.acquire()
	if err != nil {
		return FieldIgnored, err
	}
	defer st.mu.Unlock()
	st.event = event
	return fieldKind(C.go_field_event(unsafe.Pointer(st.ptr), &st.event[0]))
}

// Draw paints the first row of area, registering it for mouse input.
// A focused field places the text cursor for IME input. An unfocused
// draw ends dragging and prevents an unfinished paste from committing.
func (f *Field) Draw(s *Surface, area Rect, placeholder string, focused bool, theme Theme) error {
	if !theme.valid() {
		return ErrRange
	}
	return f.paint(s, area, placeholder, func(field, ctx unsafe.Pointer, text *C.uint8_t, n C.uint32_t) C.uint32_t {
		return C.go_field_draw(field, ctx, area.native(), text, n, flag(focused), theme.native())
	})
}

// DrawStyled paints the first row and updates its hit area. A zero DesignSystem
// selects Harbor. Use zero, StateFocused or StateDisabled. Disabled wins over
// focus. The host must stop routing events to disabled fields.
func (f *Field) DrawStyled(s *Surface, area Rect, placeholder string, state DesignState, system DesignSystem) error {
	sys, patches, err := system.native()
	if err != nil {
		return err
	}
	return f.paint(s, area, placeholder, func(field, ctx unsafe.Pointer, text *C.uint8_t, n C.uint32_t) C.uint32_t {
		return C.go_field_draw_styled(field, ctx, area.native(), text, n, sys, patches, C.uint32_t(state))
	})
}

func (f *Field) paint(s *Surface, area Rect, placeholder string, draw func(unsafe.Pointer, unsafe.Pointer, *C.uint8_t, C.uint32_t) C.uint32_t) error {
	if !area.valid() || len(placeholder) > MaxText || !utf8.ValidString(placeholder) {
		return ErrRange
	}
	st, err := f.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	screen, err := s.acquire()
	if err != nil {
		return err
	}
	defer screen.mu.Unlock()
	text := (*C.uint8_t)(unsafe.Pointer(unsafe.StringData(placeholder)))
	if draw(unsafe.Pointer(st.ptr), unsafe.Pointer(screen.ptr), text, C.uint32_t(len(placeholder))) != 1 {
		return ErrRange
	}
	return nil
}
