//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

/*
#include <tidal.h>

// Accept the opaque handle as void * to avoid boxing it per paste byte on Go 1.20.
static uint32_t go_textarea_event(void *handle, const uint32_t words[6]) {
    return tidal_textarea_event(handle, words);
}

static uint32_t go_textarea_draw_styled(tidal_textarea *editor, tidal_ctx *ctx, tidal_rect area,
        tidal_system sys, const tidal_part_patch *styles, uint32_t state) {
    sys.styles = styles;
    return tidal_textarea_draw_styled(editor, ctx, &area, &sys, state);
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

// ErrTextAreaClosed reports use of a closed or uninitialized TextArea.
var ErrTextAreaClosed = errors.New("tidal: closed text area")

// TextArea owns a native multiline editor. Copies share a lock and lifetime.
// Call Close after use. Coordinate complete frames on one goroutine.
type TextArea struct{ state *textAreaHandle }

type textAreaHandle struct {
	mu    sync.Mutex
	ptr   *C.tidal_textarea
	event [6]C.uint32_t // Reuse under mu, including during paste.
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

// Set starts a clean document, clears history, invalidates all previous
// revision tokens and places the cursor at the end.
func (a *TextArea) Set(text string) error { return a.write(text, false) }

// SetWrap controls soft wrapping. WrapNone (the default) scrolls horizontally.
// WrapWord prefers breaks after ASCII spaces and tabs. WrapGlyph breaks at
// grapheme boundaries. WrapProse also considers East Asian punctuation.
// All modes preserve bytes and edit history and survive Set. Redraw after
// a change before handling mouse input.
func (a *TextArea) SetWrap(wrap Wrap) error {
	st, err := a.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	if wrap != WrapNone && !wrap.validForText() {
		return ErrRange
	}
	switch C.tidal_textarea_set_wrap(st.ptr, C.uint32_t(wrap)) {
	case 1:
		return nil
	case 0:
		return ErrMemory
	default:
		return ErrABI
	}
}

// Wrap returns the current soft wrap mode.
func (a *TextArea) Wrap() (Wrap, error) {
	st, err := a.acquire()
	if err != nil {
		return WrapNone, err
	}
	defer st.mu.Unlock()
	mode := Wrap(C.tidal_textarea_wrap(st.ptr))
	if mode != WrapNone && !mode.validForText() {
		return WrapNone, ErrABI
	}
	return mode, nil
}

// HeightForWidth counts visual rows including space for the caret, up to
// maxRows, without moving the viewport. Width is in cells (0..MaxAxis).
// Zero width or a zero cap gives zero rows. Use math.MaxUint32 for all rows.
func (a *TextArea) HeightForWidth(width, maxRows int) (int, error) {
	st, err := a.acquire()
	if err != nil {
		return 0, err
	}
	defer st.mu.Unlock()
	if width < 0 || width > MaxAxis || uint64(maxRows) > math.MaxUint32 {
		return 0, ErrRange
	}
	rows := C.tidal_textarea_height(st.ptr, C.uint32_t(width), C.uint32_t(maxRows))
	if rows == math.MaxUint32 {
		return 0, ErrABI
	}
	return int(rows), nil
}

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

// SearchOptions controls TextArea.Find. The zero value searches forward
// for an exact match, wrapping once.
type SearchOptions struct {
	Backward   bool // Search before the selection and put the caret on the left.
	IgnoreCase bool // Use simple Unicode case folding.
	NoWrap     bool // Stop at the document edge.
}

// Find selects the next match after the selection, expanding to whole
// grapheme clusters, including CRLF. A hit cancels any drag or unfinished
// paste. A miss, including an empty query, leaves the editor unchanged.
// Query must be valid UTF-8 of at most MaxQueryBytes.
func (a *TextArea) Find(query string, opts SearchOptions) (bool, error) {
	st, err := a.acquire()
	if err != nil {
		return false, err
	}
	defer st.mu.Unlock()
	if len(query) > MaxQueryBytes {
		return false, ErrRange
	}
	var options C.uint32_t
	if opts.Backward {
		options |= C.TIDAL_SEARCH_BACKWARD
	}
	if opts.IgnoreCase {
		options |= C.TIDAL_SEARCH_IGNORE_CASE
	}
	if opts.NoWrap {
		options |= C.TIDAL_SEARCH_NO_WRAP
	}
	data := (*C.uint8_t)(unsafe.Pointer(unsafe.StringData(query)))
	switch C.tidal_textarea_find(st.ptr, data, C.uint32_t(len(query)), options) {
	case 0:
		return false, nil
	case 1:
		return true, nil
	default:
		return false, ErrRange
	}
}

// SelectBytes sets the anchor and active cursor at UTF-8 byte offsets.
// Either direction is valid. A nonempty range expands to whole grapheme
// clusters, including CRLF. Equal offsets snap left to a boundary. An offset
// outside the document or inside a UTF-8 encoding returns ErrRange and
// leaves the selection unchanged. Success ends any drag or unfinished paste.
func (a *TextArea) SelectBytes(anchor, cursor int) error {
	st, err := a.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	if !valid(anchor, cursor) || C.tidal_textarea_select(st.ptr, C.uint32_t(anchor), C.uint32_t(cursor)) != 1 {
		return ErrRange
	}
	return nil
}

// MoveTo places the cursor at a zero-based document row and display column.
// Set extend to keep the current anchor. A position inside a tab or a
// grapheme cluster snaps to its start. Large coordinates clamp to the last
// row and the end of the chosen line. Negative coordinates return ErrRange.
// Success ends any drag or unfinished paste.
func (a *TextArea) MoveTo(row, column int, extend bool) error {
	st, err := a.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	if row < 0 || column < 0 {
		return ErrRange
	}
	coord := func(n int) C.uint32_t {
		if uint64(n) > math.MaxUint32 {
			return math.MaxUint32
		}
		return C.uint32_t(n)
	}
	if C.tidal_textarea_move_to(st.ptr, coord(row), coord(column), flag(extend)) != 1 {
		return ErrABI
	}
	return nil
}

// Revision returns a nonzero token for the current edit without copying
// the text. Undo and redo restore earlier tokens. Tokens belong to this
// editor and are valid only until Set or Close.
func (a *TextArea) Revision() (uint64, error) {
	st, err := a.acquire()
	if err != nil {
		return 0, err
	}
	defer st.mu.Unlock()
	return st.revision()
}

func (st *textAreaHandle) revision() (uint64, error) {
	r := C.tidal_textarea_revision(st.ptr)
	if r == 0 {
		return 0, ErrABI
	}
	return uint64(r), nil
}

// Modified reports whether the current revision differs from the saved one.
func (a *TextArea) Modified() (bool, error) {
	st, err := a.acquire()
	if err != nil {
		return false, err
	}
	defer st.mu.Unlock()
	v := C.tidal_textarea_modified(st.ptr)
	if v > 1 {
		return false, ErrABI
	}
	return v == 1, nil
}

// MarkSaved records a successfully written revision. Pass the token from
// TextWithRevision even if editing continued. Serialize writes in the host.
// A token invalidated by Set returns ErrRange without changing the editor.
func (a *TextArea) MarkSaved(revision uint64) error {
	st, err := a.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	if C.tidal_textarea_mark_saved(st.ptr, C.uint64_t(revision)) != 1 {
		return ErrRange
	}
	return nil
}

// TextWithRevision copies the text and reads its revision under one lock.
// The returned string remains valid after further edits or Close.
func (a *TextArea) TextWithRevision() (text string, revision uint64, err error) {
	st, err := a.acquire()
	if err != nil {
		return "", 0, err
	}
	defer st.mu.Unlock()
	revision, err = st.revision()
	if err != nil {
		return "", 0, err
	}
	text, err = st.readText(false)
	if err != nil {
		return "", 0, err
	}
	return text, revision, nil
}

// SubmissionState describes whether a TextArea can submit its draft.
type SubmissionState uint32

const (
	SubmitInvalid      SubmissionState = 0
	SubmitReady        SubmissionState = C.TIDAL_SUBMIT_READY
	SubmitPendingPaste SubmissionState = C.TIDAL_SUBMIT_PENDING_PASTE
	SubmitRejected     SubmissionState = C.TIDAL_SUBMIT_REJECTED
)

// SubmissionState checks the guard without copying the document.
func (a *TextArea) SubmissionState() (SubmissionState, error) {
	st, err := a.acquire()
	if err != nil {
		return SubmitInvalid, err
	}
	defer st.mu.Unlock()
	state := SubmissionState(C.tidal_textarea_submission_state(st.ptr))
	if state < SubmitReady || state > SubmitRejected {
		return SubmitInvalid, ErrABI
	}
	return state, nil
}

// CanSubmit checks button availability. Use Submission for the action itself.
func (a *TextArea) CanSubmit() (bool, error) {
	state, err := a.SubmissionState()
	return state == SubmitReady, err
}

// Submission copies the accepted draft under one lock. Pending pastes and
// rejected input return ok=false, even before redraw. Empty drafts are valid.
func (a *TextArea) Submission() (text string, ok bool, err error) {
	st, err := a.acquire()
	if err != nil {
		return "", false, err
	}
	defer st.mu.Unlock()
	read := func(out *C.uint8_t, capacity C.uint32_t) C.uint32_t {
		return C.tidal_textarea_submission(st.ptr, out, capacity)
	}
	n := read(nil, 0)
	if n == math.MaxUint32 {
		return "", false, nil
	}
	text, err = copyTextAreaBytes(n, read)
	return text, err == nil, err
}

// AcknowledgeRejection explicitly keeps the current draft. It reports whether
// a rejection was cleared, without ending a pending paste or marking a save.
func (a *TextArea) AcknowledgeRejection() (bool, error) {
	st, err := a.acquire()
	if err != nil {
		return false, err
	}
	defer st.mu.Unlock()
	result := C.tidal_textarea_acknowledge_rejection(st.ptr)
	if result > 1 {
		return false, ErrABI
	}
	return result == 1, nil
}

// Text returns a Go-owned copy, preserving tabs and line endings.
// For a submit action, use Submission to avoid sending stale text.
func (a *TextArea) Text() (string, error) { return a.readText(false) }

// SelectedText copies just the selection in document order, preserving
// line endings. With no selection it returns an empty string.
func (a *TextArea) SelectedText() (string, error) { return a.readText(true) }

func (a *TextArea) readText(selected bool) (string, error) {
	st, err := a.acquire()
	if err != nil {
		return "", err
	}
	defer st.mu.Unlock()
	return st.readText(selected)
}

func (st *textAreaHandle) readText(selected bool) (string, error) {
	read := func(out *C.uint8_t, capacity C.uint32_t) C.uint32_t {
		if selected {
			return C.tidal_textarea_selected(st.ptr, out, capacity)
		}
		return C.tidal_textarea_text(st.ptr, out, capacity)
	}
	return copyTextAreaBytes(read(nil, 0), read)
}

func copyTextAreaBytes(n C.uint32_t, read func(*C.uint8_t, C.uint32_t) C.uint32_t) (string, error) {
	if n > MaxText {
		return "", ErrABI
	}
	if n == 0 {
		return "", nil
	}
	buf := make([]byte, n)
	if read((*C.uint8_t)(&buf[0]), n) != n || !utf8.Valid(buf) {
		return "", ErrABI
	}
	return string(buf), nil
}

// TextAreaState uses logical lines and zero-based cell columns, even with
// soft wrapping. The selection is a half-open range of UTF-8 byte offsets,
// equal when empty. Use HeightForWidth for the number of visual rows.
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

// Paste delivers one complete paste in a single native call. It replaces
// the selection as one undoable edit, converting bare CR to LF and keeping
// CRLF intact. The editor neither modifies nor retains data. Calling Paste
// ends any unfinished paste stream or pointer drag.
//
// Pass truncated=true if the host dropped any bytes. Truncated, invalid
// or oversized input returns EditRejected without changing the text or
// selection. A complete empty paste returns EditIgnored.
func (a *TextArea) Paste(data []byte, truncated bool) (EditKind, error) {
	st, err := a.acquire()
	if err != nil {
		return EditIgnored, err
	}
	defer st.mu.Unlock()
	if len(data) > MaxText {
		// Reject through the editor without narrowing an arbitrary Go length.
		data, truncated = nil, true
	}
	ptr := (*C.uint8_t)(unsafe.Pointer(unsafe.SliceData(data)))
	return editKind(C.tidal_textarea_paste(st.ptr, ptr, C.uint32_t(len(data)), flag(truncated)))
}

// CancelPaste discards an unfinished paste without changing text, selection,
// revision or undo history. The interrupted paste blocks Submission.
// Call it if focus routing drops PasteEnd.
func (a *TextArea) CancelPaste() error {
	st, err := a.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	C.tidal_textarea_cancel_paste(st.ptr)
	return nil
}

// Handle routes one event. Send paste events in order to the focused editor,
// or use Paste if the host already has the full payload. EditRejected signals
// rejected input. A malformed Event returns ErrRange.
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
	st.event = raw
	return editKind(C.go_textarea_event(unsafe.Pointer(st.ptr), &st.event[0]))
}

func editKind(n C.uint32_t) (EditKind, error) {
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
	return a.paint(s, func(editor *C.tidal_textarea, ctx *C.tidal_ctx) C.uint32_t {
		r, t := area.native(), theme.native()
		return C.tidal_textarea_draw(editor, ctx, &r, flag(focused), &t)
	})
}

// DrawStyled paints the editor and updates its hit area. A zero DesignSystem
// selects Harbor. Use zero, StateFocused or StateDisabled. Disabled wins over
// focus. The host must stop routing events to disabled editors.
func (a *TextArea) DrawStyled(s *Surface, area Rect, state DesignState, system DesignSystem) error {
	if !area.valid() {
		return ErrRange
	}
	sys, patches, err := system.native()
	if err != nil {
		return err
	}
	return a.paint(s, func(editor *C.tidal_textarea, ctx *C.tidal_ctx) C.uint32_t {
		return C.go_textarea_draw_styled(editor, ctx, area.native(), sys, patches, C.uint32_t(state))
	})
}

func (a *TextArea) paint(s *Surface, draw func(*C.tidal_textarea, *C.tidal_ctx) C.uint32_t) error {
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
	if draw(editor.ptr, st.ptr) != 1 {
		return ErrRange
	}
	return nil
}
