//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

/*
#include <tidal.h>

static uint32_t go_restyle(void *ctx, tidal_rect area, uint32_t fg, uint32_t bg,
        uint32_t opacity, uint32_t add, uint32_t remove) {
    return tidal_restyle(ctx, &area, fg, bg, opacity, add, remove);
}
*/
import "C"

import "unsafe"

// StylePatch changes the appearance of existing glyphs. Nil colors are kept.
// Opacity applies only to colors. Use 255 to replace, 0 for attributes alone.
// Remove is applied first, then Add. The zero patch changes nothing.
type StylePatch struct {
	FG, BG      *Color
	Opacity     int
	Add, Remove Attrs
}

func patchColor(color *Color) (C.uint32_t, bool) {
	if color == nil {
		return C.TIDAL_KEEP_COLOR, true
	}
	return C.uint32_t(*color), *color <= 0xffffff
}

// Restyle changes complete glyphs inside area without moving the text cursor.
// It skips clipped halves of wide glyphs and reserved image cells. Redraw the
// base before repeating a translucent patch to avoid accumulating the tint.
func (s *Surface) Restyle(area Rect, patch StylePatch) error {
	fg, fgOK := patchColor(patch.FG)
	bg, bgOK := patchColor(patch.BG)
	if !area.valid() || !fgOK || !bgOK || patch.Opacity < 0 || patch.Opacity > 255 || patch.Add|patch.Remove > 63 {
		return ErrRange
	}
	st, err := s.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	if C.go_restyle(unsafe.Pointer(st.ptr), area.native(), fg, bg, C.uint32_t(patch.Opacity),
		C.uint32_t(patch.Add), C.uint32_t(patch.Remove)) != 1 {
		return ErrRange
	}
	return nil
}

// Canvas is a clipped view of a Surface. All coordinates except Bounds are
// local. Copies share the grid. A size change or Close invalidates every
// view, after which drawing returns ErrClosed. Recreate views each frame.
// As on Surface, overwriting half an old wide glyph also clears its other
// half to a space, even across a boundary. Restyle skips such glyphs.
type Canvas struct {
	surface Surface
	bounds  Rect
}

// View clips an absolute rectangle to the surface. A valid empty view
// accepts drawing commands but paints nothing.
func (s *Surface) View(area Rect) (Canvas, error) {
	if !area.valid() {
		return Canvas{}, ErrRange
	}
	st, err := s.acquire()
	if err != nil {
		return Canvas{}, err
	}
	defer st.mu.Unlock()
	return Canvas{
		surface: Surface{state: st, viewID: st.resizeID},
		bounds:  clipLocal(Rect{Width: st.w, Height: st.h}, area),
	}, nil
}

// Bounds returns absolute coordinates for layout and hit testing, or the
// zero rectangle for a closed, resized or uninitialized view.
func (c Canvas) Bounds() Rect {
	st, err := c.surface.acquire()
	if err != nil {
		return Rect{}
	}
	st.mu.Unlock()
	return c.bounds
}

// Area returns the full local rectangle, starting at (0, 0).
func (c Canvas) Area() Rect {
	r := c.Bounds()
	return Rect{Width: r.Width, Height: r.Height}
}

// Clamp before translating so even the largest valid coordinates cannot
// overflow. Callers validate both rectangles before clipping.
func clipLocal(parent, r Rect) Rect {
	if r.X > parent.Width {
		r.X = parent.Width
	}
	if r.Y > parent.Height {
		r.Y = parent.Height
	}
	if r.Width > parent.Width-r.X {
		r.Width = parent.Width - r.X
	}
	if r.Height > parent.Height-r.Y {
		r.Height = parent.Height - r.Y
	}
	r.X += parent.X
	r.Y += parent.Y
	return r
}

// View clips a local rectangle to this canvas and starts a new origin there.
func (c Canvas) View(area Rect) (Canvas, error) {
	if !area.valid() {
		return Canvas{}, ErrRange
	}
	st, err := c.surface.acquire()
	if err != nil {
		return Canvas{}, err
	}
	st.mu.Unlock()
	c.bounds = clipLocal(c.bounds, area)
	return c, nil
}

// Inset returns a child with dx columns and dy rows removed on both sides.
// An inset larger than the available space leaves an empty view.
func (c Canvas) Inset(dx, dy int) (Canvas, error) {
	if !valid(dx, dy) {
		return Canvas{}, ErrRange
	}
	r := Rect{X: dx, Y: dy}
	if dx <= c.bounds.Width/2 {
		r.Width = c.bounds.Width - 2*dx
	}
	if dy <= c.bounds.Height/2 {
		r.Height = c.bounds.Height - 2*dy
	}
	return c.View(r)
}

// Single-row primitives take only a width, so hide rows below this view
// explicitly even when the parent has more space.
func (c Canvas) row(x, y, width int) Rect {
	r := c.absolute(Rect{x, y, width, 1})
	if r.Height == 0 {
		r.Width = 0
	}
	return r
}

// Text writes as many complete glyphs as fit on one local row.
func (c Canvas) Text(x, y int, text string, style Style) (int, error) {
	return c.TextN(x, y, MaxAxis, text, style)
}

// TextN further limits Text to maxColumns cells.
func (c Canvas) TextN(x, y, maxColumns int, text string, style Style) (int, error) {
	r := c.row(x, y, maxColumns)
	return c.surface.TextN(r.X, r.Y, r.Width, text, style)
}

// Fill tiles a local rectangle. A wide rune leaves a space in an odd last column.
func (c Canvas) Fill(x, y, width, height int, ch rune, style Style) error {
	r := c.absolute(Rect{x, y, width, height})
	return c.surface.Fill(r.X, r.Y, r.Width, r.Height, ch, style)
}

// Progress draws a fraction in [0, 1] across the visible columns.
func (c Canvas) Progress(x, y, width int, value float64, fg, bg Color) error {
	r := c.row(x, y, width)
	return c.surface.Progress(r.X, r.Y, r.Width, value, fg, bg)
}

// CellAt returns a copy of the local cell, with ok=false outside the view.
func (c Canvas) CellAt(x, y int) (Cell, bool, error) {
	if x < 0 || x >= c.bounds.Width || y < 0 || y >= c.bounds.Height {
		return c.surface.CellAt(-1, -1)
	}
	return c.surface.CellAt(c.bounds.X+x, c.bounds.Y+y)
}

// Translate valid areas only. Surface methods reject invalid arguments even
// if the rectangle would have been clipped away.
func (c Canvas) absolute(area Rect) Rect {
	if !area.valid() {
		return area
	}
	return clipLocal(c.bounds, area)
}

// Restyle applies a patch to complete glyphs in a local rectangle.
func (c Canvas) Restyle(area Rect, patch StylePatch) error {
	return c.surface.Restyle(c.absolute(area), patch)
}

// Label aligns a single line in the visible part of area.
func (c Canvas) Label(area Rect, text string, align Alignment, theme Theme) error {
	return c.surface.Label(c.absolute(area), text, align, theme)
}

// LabelStyle draws an aligned label with a custom style.
func (c Canvas) LabelStyle(area Rect, text string, align Alignment, style Style) error {
	return c.surface.LabelStyle(c.absolute(area), text, align, style)
}

// Button draws a normal or focused button in a local rectangle.
func (c Canvas) Button(area Rect, text string, focused bool, theme Theme) error {
	return c.surface.Button(c.absolute(area), text, focused, theme)
}

// ButtonState draws a button with the requested appearance.
func (c Canvas) ButtonState(area Rect, text string, state ButtonState, theme Theme) error {
	return c.surface.ButtonState(c.absolute(area), text, state, theme)
}

// Checkbox draws a check mark and label on the first visible row.
func (c Canvas) Checkbox(area Rect, text string, checked bool, state ButtonState, theme Theme) error {
	return c.surface.Checkbox(c.absolute(area), text, checked, state, theme)
}
