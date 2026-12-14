//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

/*
#include <tidal.h>

// Pass layout values by copy. Only the two strings are borrowed from Go.
typedef struct { tidal_form_layout layout; uint32_t ok; } go_form_result;
static go_form_result go_form_row(void *ctx, tidal_rect area,
        const uint8_t *label, uint32_t label_len, const uint8_t *message, uint32_t message_len,
        tidal_form_options opts, tidal_theme theme) {
    go_form_result out = {0};
    out.ok = tidal_form_row(ctx, &area, label, label_len, message, message_len, &opts, &theme, &out.layout);
    return out;
}
*/
import "C"

import "unsafe"

// FormStatus marks a row without relying on color.
type FormStatus uint32

const (
	FormNormal  FormStatus = C.TIDAL_FORM_NORMAL  // No marker.
	FormPending FormStatus = C.TIDAL_FORM_PENDING // ~
	FormValid   FormStatus = C.TIDAL_FORM_VALID   // +
	FormInvalid FormStatus = C.TIDAL_FORM_INVALID // !
)

// FormRow describes the surroundings of a single-row control. Label and
// Message are single-line UTF-8 literals with a combined limit of MaxText bytes.
// Use the same LabelWidth and MinInput across a group to align the inputs.
type FormRow struct {
	Label, Message string
	Status         FormStatus
	LabelWidth     int  // Minimum label column in cells. Longer labels use their own width.
	MinInput       int  // Stack the label above the input below this threshold. Zero selects 12.
	ReserveMessage bool // Keep room for the marker and message as validation changes.
}

// FormLayout uses local coordinates within the supplied row, even for
// nested canvases. Hidden parts have zero width. Height is the desired
// row count at this width, which can exceed the available height.
type FormLayout struct {
	Label, Input, Message, Marker         Rect
	Height                                int
	Stacked, LabelClipped, MessageClipped bool
}

// MeasureFormRow computes a layout without drawing. Both dimensions must
// be in 0..MaxAxis. Pass height zero to query the desired Height alone.
func MeasureFormRow(width, height int, row FormRow) (FormLayout, error) {
	if width < 0 || height < 0 || width > MaxAxis || height > MaxAxis {
		return FormLayout{}, ErrRange
	}
	return formRow(nil, Rect{Width: width, Height: height}, row, DefaultTheme())
}

// FormRow clips area and draws the label, status and message. It leaves the
// input and its text cursor to the caller. Pass one theme or omit it for
// DefaultTheme. Invalid arguments return ErrRange without drawing.
func (s *Surface) FormRow(area Rect, row FormRow, theme ...Theme) (FormLayout, error) {
	if !area.valid() || len(theme) > 1 {
		return FormLayout{}, ErrRange
	}
	colors := DefaultTheme()
	if len(theme) == 1 {
		colors = theme[0]
	}
	st, err := s.acquire()
	if err != nil {
		return FormLayout{}, err
	}
	defer st.mu.Unlock()
	return formRow(st.ptr, area, row, colors)
}

// FormRow draws in a local rectangle and returns coordinates relative to
// that rectangle. For a row filling c, call c.View(layout.Input) to obtain
// the input's absolute Bounds for Field.Draw and focus routing.
func (c Canvas) FormRow(area Rect, row FormRow, theme ...Theme) (FormLayout, error) {
	return c.surface.FormRow(c.absolute(area), row, theme...)
}

func formRow(ctx *C.tidal_ctx, area Rect, row FormRow, theme Theme) (FormLayout, error) {
	if !valid(row.LabelWidth, row.MinInput) || row.Status > FormInvalid || !theme.valid() ||
		len(row.Label) > MaxText-len(row.Message) {
		return FormLayout{}, ErrRange
	}
	opts := C.tidal_form_options{
		label_width: C.uint32_t(row.LabelWidth), min_input: C.uint32_t(row.MinInput),
		status: C.uint32_t(row.Status), reserve_message: flag(row.ReserveMessage),
	}
	out := C.go_form_row(unsafe.Pointer(ctx), area.native(),
		(*C.uint8_t)(unsafe.Pointer(unsafe.StringData(row.Label))), C.uint32_t(len(row.Label)),
		(*C.uint8_t)(unsafe.Pointer(unsafe.StringData(row.Message))), C.uint32_t(len(row.Message)),
		opts, theme.native())
	if out.ok != 1 {
		return FormLayout{}, ErrRange
	}
	p := out.layout
	return FormLayout{
		Label: rectFrom(p.label), Input: rectFrom(p.input), Message: rectFrom(p.message), Marker: rectFrom(p.marker),
		Height: int(p.height), Stacked: p.stacked != 0,
		LabelClipped: p.label_clipped != 0, MessageClipped: p.message_clipped != 0,
	}, nil
}
