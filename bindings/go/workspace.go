//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

/*
#include <tidal.h>

// Keep structures with borrowed pointers on the C stack. Go supplies
// pointer-free patch storage and strings only for the duration of one call.
static uint32_t go_system_style(tidal_system sys, const tidal_part_patch *styles,
        uint32_t part, uint32_t state, tidal_style *out) {
    sys.styles = styles;
    return tidal_system_style(&sys, part, state, out);
}
static uint32_t go_system_spacing(tidal_system sys, const tidal_part_patch *styles,
        uint32_t width, uint32_t *out) {
    sys.styles = styles;
    return tidal_system_spacing(&sys, width, out);
}
static uint32_t go_workspace_split(tidal_system sys, const tidal_part_patch *styles,
        tidal_rect area, tidal_workspace_options options, tidal_workspace *out) {
    sys.styles = styles;
    return tidal_workspace_split(&area, &sys, &options, out);
}
static uint32_t go_workspace_panel(tidal_system sys, const tidal_part_patch *styles,
        tidal_ctx *ctx, tidal_rect area, _GoString_ title, tidal_rect *out) {
    sys.styles = styles;
    return tidal_workspace_panel(ctx, &area, &sys, _GoStringPtr(title), _GoStringLen(title), out);
}
static uint32_t go_workspace_heading(tidal_system sys, const tidal_part_patch *styles,
        tidal_ctx *ctx, tidal_rect area, _GoString_ title, _GoString_ context,
        _GoString_ meta, uint32_t inset) {
    sys.styles = styles;
    tidal_heading heading = {
        _GoStringPtr(title), _GoStringLen(title), _GoStringPtr(context), _GoStringLen(context),
        _GoStringPtr(meta), _GoStringLen(meta), inset
    };
    return tidal_workspace_heading(ctx, &area, &sys, &heading);
}
static uint32_t go_workspace_row(tidal_system sys, const tidal_part_patch *styles,
        tidal_ctx *ctx, tidal_rect area, _GoString_ label, _GoString_ meta,
        uint32_t state, uint32_t strong, uint32_t minimum, uint32_t start, uint32_t end,
        tidal_row_layout *out) {
    sys.styles = styles;
    tidal_row row = {
        _GoStringPtr(label), _GoStringLen(label), _GoStringPtr(meta), _GoStringLen(meta),
        state, strong, minimum, start, end
    };
    return tidal_workspace_row(ctx, &area, &sys, &row, out);
}

// Pack text once and reconstruct the borrowed slices here, so no array of
// pointers to Go strings crosses cgo.
enum { go_max_status = 64 };
typedef struct { uint32_t len, short_len, part, priority, trailing, reserve; } go_status_fact;
typedef struct { go_status_fact facts[go_max_status]; } go_status_input;
typedef struct { tidal_status_slot slots[go_max_status]; uint32_t ok; } go_status_output;

static go_status_output go_workspace_status(tidal_system sys, const tidal_part_patch *styles,
        tidal_ctx *ctx, tidal_rect area, go_status_input input, _GoString_ text, uint32_t count) {
    sys.styles = styles;
    go_status_output out = {0};
    tidal_status_fact facts[go_max_status];
    const char *p = _GoStringPtr(text);
    for (uint32_t i = 0; i < count; i++) {
        go_status_fact f = input.facts[i];
        facts[i] = (tidal_status_fact){p, f.len, p + f.len, f.short_len,
                                       f.part, f.priority, f.trailing, f.reserve};
        p += f.len + f.short_len;
    }
    out.ok = tidal_workspace_status(ctx, &area, &sys, facts, count, out.slots);
    return out;
}
*/
import "C"

import (
	"math"
	"strings"
)

// DesignPart identifies a style within a DesignSystem.
type DesignPart uint32

const (
	PartBody       DesignPart = C.TIDAL_PART_BODY
	PartTitle      DesignPart = C.TIDAL_PART_TITLE
	PartSecondary  DesignPart = C.TIDAL_PART_SECONDARY
	PartAccent     DesignPart = C.TIDAL_PART_ACCENT
	PartRule       DesignPart = C.TIDAL_PART_RULE
	PartRow        DesignPart = C.TIDAL_PART_ROW
	PartMarker     DesignPart = C.TIDAL_PART_MARKER
	PartLineNumber DesignPart = C.TIDAL_PART_LINE_NUMBER
	PartMatch      DesignPart = C.TIDAL_PART_MATCH
	PartSuccess    DesignPart = C.TIDAL_PART_SUCCESS
	PartWarning    DesignPart = C.TIDAL_PART_WARNING
	PartDanger     DesignPart = C.TIDAL_PART_DANGER
	PartField      DesignPart = C.TIDAL_PART_FIELD
	PartButton     DesignPart = C.TIDAL_PART_BUTTON
	PartTab        DesignPart = C.TIDAL_PART_TAB
	PartHeader     DesignPart = C.TIDAL_PART_HEADER
	PartFooter     DesignPart = C.TIDAL_PART_FOOTER
)

// Density selects the default inset and gap in cells.
type Density uint32

const (
	DensityRegular  Density = C.TIDAL_REGULAR
	DensityCompact  Density = C.TIDAL_COMPACT
	DensitySpacious Density = C.TIDAL_SPACIOUS
)

// DesignSystem shares colors and spacing across painters. The zero value
// selects Harbor with regular spacing. Non-nil overrides can specify zero.
// Styles are applied after interaction state. Use Opacity 255 for solid colors.
type DesignSystem struct {
	Theme                *Theme
	Density              Density
	InsetCells, GapCells *int
	Styles               map[DesignPart]StylePatch
}

func (d DesignSystem) native() (C.tidal_system, *C.tidal_part_patch, error) {
	sys := C.tidal_system{density: C.uint32_t(d.Density)}
	if d.Theme != nil {
		sys.flags |= C.TIDAL_USE_THEME
		sys.theme = d.Theme.native()
	}
	if d.InsetCells != nil {
		if !valid(*d.InsetCells) {
			return sys, nil, ErrRange
		}
		sys.flags |= C.TIDAL_USE_INSET
		sys.inset_cells = C.uint32_t(*d.InsetCells)
	}
	if d.GapCells != nil {
		if !valid(*d.GapCells) {
			return sys, nil, ErrRange
		}
		sys.flags |= C.TIDAL_USE_GAP
		sys.gap_cells = C.uint32_t(*d.GapCells)
	}
	if len(d.Styles) == 0 {
		return sys, nil, nil
	}
	if len(d.Styles) > int(PartFooter)+1 {
		return sys, nil, ErrRange
	}
	patches := make([]C.tidal_part_patch, 0, len(d.Styles))
	for part, p := range d.Styles {
		fg, fgOK := patchColor(p.FG)
		bg, bgOK := patchColor(p.BG)
		if !fgOK || !bgOK || p.Opacity < 0 || p.Opacity > 255 {
			return sys, nil, ErrRange
		}
		patches = append(patches, C.tidal_part_patch{
			part: C.uint32_t(part), fg: fg, bg: bg, opacity: C.uint32_t(p.Opacity),
			add: C.uint32_t(p.Add), remove: C.uint32_t(p.Remove),
		})
	}
	sys.count = C.uint32_t(len(patches))
	return sys, &patches[0], nil
}

// Style resolves a complete cell style. Invalid parts, states or system
// settings return ErrRange.
func (d DesignSystem) Style(part DesignPart, state DesignState) (Style, error) {
	sys, patches, err := d.native()
	var out C.tidal_style
	if err != nil || C.go_system_style(sys, patches, C.uint32_t(part), C.uint32_t(state), &out) != 1 {
		return Style{}, ErrRange
	}
	return Style{FG: Color(out.fg), BG: Color(out.bg), Attrs: Attrs(out.attrs)}, nil
}

// Spacing returns the inset per side and gap between panes, clamped to
// fit width. Width and explicit spacings must be in 0..MaxAxis.
func (d DesignSystem) Spacing(width int) (inset, gap int, err error) {
	sys, patches, err := d.native()
	var out [2]C.uint32_t
	if err != nil || !valid(width) || C.go_system_spacing(sys, patches, C.uint32_t(width), &out[0]) != 1 {
		return 0, 0, ErrRange
	}
	return int(out[0]), int(out[1]), nil
}

// WorkspaceOptions sizes the list in cells or as a percentage of the full
// area. If all four sizes are zero, Split uses DefaultWorkspaceOptions.
// To customize a single value, start with DefaultWorkspaceOptions.
type WorkspaceOptions struct {
	Breakpoint, Minimum, Maximum, Percent int
	DetailOnly                            bool // Prefer the detail when both panes cannot fit.
}

// DefaultWorkspaceOptions splits at 80 columns and allocates 40 percent
// to the list, clamped to 30..52 cells.
func DefaultWorkspaceOptions() WorkspaceOptions {
	return WorkspaceOptions{Breakpoint: 80, Minimum: 30, Maximum: 52, Percent: 40}
}

// Workspace holds absolute pane bounds. List has zero width when only
// Detail is shown. Check HasDetail before using Detail.
type Workspace struct {
	List, Detail Rect
	HasDetail    bool
}

// Split calculates pane bounds without a surface. All coordinates
// including exclusive ends must be in 0..MaxAxis.
func (d DesignSystem) Split(area Rect, options WorkspaceOptions) (Workspace, error) {
	if options.Breakpoint == 0 && options.Minimum == 0 && options.Maximum == 0 && options.Percent == 0 {
		detail := options.DetailOnly
		options = DefaultWorkspaceOptions()
		options.DetailOnly = detail
	}
	if !area.valid() || !valid(options.Breakpoint, options.Minimum, options.Maximum, options.Percent) {
		return Workspace{}, ErrRange
	}
	o := C.tidal_workspace_options{
		breakpoint: C.uint32_t(options.Breakpoint), minimum: C.uint32_t(options.Minimum),
		maximum: C.uint32_t(options.Maximum), percent: C.uint32_t(options.Percent), detail_only: flag(options.DetailOnly),
	}
	sys, patches, err := d.native()
	var out C.tidal_workspace
	if err != nil || C.go_workspace_split(sys, patches, area.native(), o, &out) != 1 {
		return Workspace{}, ErrRange
	}
	return Workspace{List: rectFrom(out.list), Detail: rectFrom(out.detail), HasDetail: out.has_detail != 0}, nil
}

// WorkspacePanel clears the clipped area, paints the border and single-line
// UTF-8 title, and returns absolute content bounds.
func (s *Surface) WorkspacePanel(area Rect, title string, d DesignSystem) (Rect, error) {
	if !area.valid() || len(title) > MaxText {
		return Rect{}, ErrRange
	}
	st, err := s.acquire()
	if err != nil {
		return Rect{}, err
	}
	defer st.mu.Unlock()
	sys, patches, err := d.native()
	var out C.tidal_rect
	if err != nil || C.go_workspace_panel(sys, patches, st.ptr, area.native(), title, &out) != 1 {
		return Rect{}, ErrRange
	}
	return rectFrom(out), nil
}

// WorkspaceHeading gives the title priority over its context prefix and
// metadata. Nil Inset inherits the design system's spacing.
type WorkspaceHeading struct {
	Title, Context, Meta string
	Inset                *int
}

// WorkspaceHeading paints the first line of area. Text must be single-line
// UTF-8 and fit in MaxText bytes combined.
func (s *Surface) WorkspaceHeading(area Rect, h WorkspaceHeading, d DesignSystem) error {
	if !area.valid() || len(h.Title) > MaxText-len(h.Context) || len(h.Meta) > MaxText-len(h.Title)-len(h.Context) {
		return ErrRange
	}
	inset := C.uint32_t(math.MaxUint32)
	if h.Inset != nil {
		if !valid(*h.Inset) {
			return ErrRange
		}
		inset = C.uint32_t(*h.Inset)
	}
	st, err := s.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	sys, patches, err := d.native()
	if err != nil || C.go_workspace_heading(sys, patches, st.ptr, area.native(), h.Title, h.Context, h.Meta, inset) != 1 {
		return ErrRange
	}
	return nil
}

// WorkspaceRow describes one selectable record. Label and Meta are
// single-line UTF-8 with a combined limit of MaxText bytes.
type WorkspaceRow struct {
	Label, Meta          string
	State                DesignState
	Strong               bool
	Minimum              *int // Reserve this many cells before adding Meta. Nil selects 12.
	MatchStart, MatchEnd int  // Half-open range on UTF-8 byte boundaries, or both zero.
}

// RowLayout gives absolute column bounds and the full label width in cells.
// Meta has zero width when hidden.
type RowLayout struct {
	Label, Meta Rect
	LabelCells  int
	Clipped     bool
}

// MeasureRow computes row geometry without painting or clipping to a surface.
func (d DesignSystem) MeasureRow(area Rect, row WorkspaceRow) (RowLayout, error) {
	return d.row(nil, area, row)
}

// WorkspaceRow paints the first line of the clipped area and returns the
// resulting layout. Invalid arguments return ErrRange without drawing.
func (s *Surface) WorkspaceRow(area Rect, row WorkspaceRow, d DesignSystem) (RowLayout, error) {
	st, err := s.acquire()
	if err != nil {
		return RowLayout{}, err
	}
	defer st.mu.Unlock()
	return d.row(st.ptr, area, row)
}

func (d DesignSystem) row(ctx *C.tidal_ctx, area Rect, row WorkspaceRow) (RowLayout, error) {
	minimum := 12
	if row.Minimum != nil {
		minimum = *row.Minimum
	}
	if !area.valid() || !valid(minimum, row.MatchStart, row.MatchEnd) || len(row.Label) > MaxText-len(row.Meta) {
		return RowLayout{}, ErrRange
	}
	sys, patches, err := d.native()
	var out C.tidal_row_layout
	if err != nil || C.go_workspace_row(sys, patches, ctx, area.native(), row.Label, row.Meta,
		C.uint32_t(row.State), flag(row.Strong), C.uint32_t(minimum), C.uint32_t(row.MatchStart), C.uint32_t(row.MatchEnd), &out) != 1 {
		return RowLayout{}, ErrRange
	}
	return RowLayout{Label: rectFrom(out.label), Meta: rectFrom(out.meta), LabelCells: int(out.label_cells), Clipped: out.clipped != 0}, nil
}

// StatusFact is one whole phrase on a workspace status line. Text and
// any alternative must be single-line UTF-8 with a visible glyph.
type StatusFact struct {
	Text, Short  string      // Empty Short omits the alternative.
	Part         *DesignPart // Nil selects PartSecondary.
	Priority     int         // 0..255, higher first.
	Trailing     bool        // Align with the right edge, in source order.
	ReserveCells int         // Preferred width (0..MaxAxis), used only when all reservations fit.
}

// StatusForm identifies which phrase fit.
type StatusForm uint32

const (
	StatusHidden StatusForm = C.TIDAL_STATUS_HIDDEN
	StatusFull   StatusForm = C.TIDAL_STATUS_FULL
	StatusShort  StatusForm = C.TIDAL_STATUS_SHORT
)

// StatusSlot gives absolute text bounds, excluding reserved space.
// A hidden phrase has the zero value.
type StatusSlot struct {
	Bounds Rect
	Form   StatusForm
}

// MeasureStatus lays out up to 64 phrases without clipping to a surface.
// Higher priorities fit first, with ties decided by input order. Full phrases
// return before reservations as the line grows. Slots follow input order.
// All text and alternatives share a MaxText byte limit.
func (d DesignSystem) MeasureStatus(area Rect, facts []StatusFact) ([]StatusSlot, error) {
	return d.status(nil, area, facts)
}

// WorkspaceStatus paints the first line of the clipped area without an inset.
// It returns one slot per input, or ErrRange without drawing on invalid input.
func (s *Surface) WorkspaceStatus(area Rect, facts []StatusFact, d DesignSystem) ([]StatusSlot, error) {
	st, err := s.acquire()
	if err != nil {
		return nil, err
	}
	defer st.mu.Unlock()
	return d.status(st.ptr, area, facts)
}

func (d DesignSystem) status(ctx *C.tidal_ctx, area Rect, facts []StatusFact) ([]StatusSlot, error) {
	if !area.valid() || len(facts) > C.go_max_status {
		return nil, ErrRange
	}
	sys, patches, err := d.native()
	if err != nil {
		return nil, err
	}
	var input C.go_status_input
	total := 0
	for i, f := range facts {
		if f.Text == "" || len(f.Text) > MaxText-total || len(f.Short) > MaxText-total-len(f.Text) ||
			f.Priority < 0 || f.Priority > 255 || f.ReserveCells < 0 || f.ReserveCells > MaxAxis {
			return nil, ErrRange
		}
		total += len(f.Text) + len(f.Short)
		part := PartSecondary
		if f.Part != nil {
			part = *f.Part
		}
		input.facts[i] = C.go_status_fact{
			len: C.uint32_t(len(f.Text)), short_len: C.uint32_t(len(f.Short)),
			part: C.uint32_t(part), priority: C.uint32_t(f.Priority),
			trailing: flag(f.Trailing), reserve: C.uint32_t(f.ReserveCells),
		}
	}
	var text strings.Builder
	text.Grow(total)
	for _, f := range facts {
		text.WriteString(f.Text)
		text.WriteString(f.Short)
	}
	out := C.go_workspace_status(sys, patches, ctx, area.native(), input, text.String(), C.uint32_t(len(facts)))
	if out.ok != 1 {
		return nil, ErrRange
	}
	slots := make([]StatusSlot, len(facts))
	for i := range slots {
		slot := out.slots[i]
		slots[i] = StatusSlot{Bounds: rectFrom(slot.bounds), Form: StatusForm(slot.form)}
	}
	return slots, nil
}
