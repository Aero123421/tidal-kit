//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

/*
#include <tidal.h>

// Return by value to keep the output on the C stack. Go 1.20 also boxes
// pointers to incomplete C types during cgo checks, so take the native
// pointer as void * for this synchronous call.
typedef struct { tidal_image_metrics metrics; uint32_t visible; } go_image_measurement;

static go_image_measurement go_measure_image(void *ctx, tidal_rect r) {
    go_image_measurement out = {0};
    out.visible = tidal_measure_image((tidal_ctx *)ctx, r.x, r.y, r.w, r.h, &out.metrics);
    return out;
}
*/
import "C"

import "unsafe"

// ImageFit controls how an image fits in the visible part of a cell rectangle.
type ImageFit uint32

const (
	ImageContain ImageFit = C.TIDAL_IMAGE_CONTAIN // Preserve aspect ratio, padding with Background.
	ImageStretch ImageFit = C.TIDAL_IMAGE_STRETCH // Fill the area by scaling each axis independently.
	ImageCover   ImageFit = C.TIDAL_IMAGE_COVER   // Preserve aspect ratio and crop at the center.
)

// ImageMode chooses the representation of RGB pixels in terminal cells.
type ImageMode uint32

const (
	ImageQuadrants ImageMode = C.TIDAL_IMAGE_QUADRANTS // Four area samples, two colors per cell.
	ImageHalf      ImageMode = C.TIDAL_IMAGE_HALF      // Two vertical samples per cell.
	ImageMono      ImageMode = C.TIDAL_IMAGE_MONO      // ASCII luminance ramp.
)

// ImageOptions defaults to ImageContain, ImageQuadrants and black padding.
// A Surface set to Mono always uses ImageMono. Set the mode before drawing.
type ImageOptions struct {
	Fit        ImageFit
	Mode       ImageMode
	Background Color
}

// PaneKind identifies the source of a pane's target dimensions.
type PaneKind uint32

const (
	PaneCells     PaneKind = C.TIDAL_PANE_CELLS     // Terminal cells, including mono and headless output.
	PaneEstimated PaneKind = C.TIDAL_PANE_ESTIMATED // Pixel target estimated from the grid.
	PaneMeasured  PaneKind = C.TIDAL_PANE_MEASURED  // Pixel target based on measured dimensions or SixelCell.
)

// ImageMetrics describes the visible portion of a pane. Width and Height
// are target pixels, using nominal 8×16 cells unless the size is known. For a
// generated image allocate RasterWidth by RasterHeight instead. This size
// preserves the aspect ratio within rounding, samples cells at 4×8 and is
// capped at 4096 per axis and 1,048,576 pixels in total.
type ImageMetrics struct {
	Width, Height             int
	RasterWidth, RasterHeight int
	Kind                      PaneKind
}

// MeasureImage measures the visible part of a local rectangle, using the
// same target and raster rules as Surface.MeasureImage.
func (c Canvas) MeasureImage(area Rect) (ImageMetrics, bool, error) {
	return c.surface.MeasureImage(c.absolute(area))
}

// DrawRGB fits the full source into the visible part of a local rectangle
// after clipping to this canvas. It uses the same options as Surface.DrawRGB.
func (c Canvas) DrawRGB(area Rect, src []byte, width, height int, opts ImageOptions) error {
	return c.surface.DrawRGB(c.absolute(area), src, width, height, opts)
}

// MeasureImage reports a clipped pane's target and recommended raster for
// this frame. Call after setting the color mode, just before drawing. An
// empty or fully clipped area returns ok=false and no error. Measuring
// changes no pixels or placements. A complex overlay or presentation limit
// can still cause a pixel target to fall back to cells. ImagesSixel needs
// an exact pixel grid and at least six pixels below the pane to avoid
// scrolling. It never uses an estimated pixel target.
func (s *Surface) MeasureImage(area Rect) (metrics ImageMetrics, ok bool, err error) {
	if !area.valid() {
		return ImageMetrics{}, false, ErrRange
	}
	st, err := s.acquire()
	if err != nil {
		return ImageMetrics{}, false, err
	}
	defer st.mu.Unlock()
	result := C.go_measure_image(unsafe.Pointer(st.ptr), area.native())
	if result.visible == 0 {
		return ImageMetrics{}, false, nil
	}
	m := result.metrics
	return ImageMetrics{
		Width: int(m.width), Height: int(m.height),
		RasterWidth: int(m.raster_width), RasterHeight: int(m.raster_height),
		Kind: PaneKind(m.kind),
	}, true, nil
}

// DrawRGB fits a tightly packed RGB24 image into area after clipping to the
// grid. Source dimensions are 1..8192 each with at most 16,777,216 pixels.
// The call borrows exactly 3*width*height bytes in R,G,B row order. It needs
// only the core library. For embedded graphics, draw the image again each
// frame before painting labels or menus. A partly covered pane can
// keep pixels in up to 16 visible rectangles if each cell spans
// whole pixels on both axes of the transferred bitmap. Other partial
// overlaps, monochrome output and headless screens use cells.
func (s *Surface) DrawRGB(area Rect, src []byte, width, height int, opts ImageOptions) error {
	if !area.valid() || width <= 0 || height <= 0 || width > MaxAxis || height > MaxAxis ||
		width*height > 16<<20 || len(src) != 3*width*height || opts.Background > 0xffffff {
		return ErrRange
	}
	st, err := s.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	if C.tidal_draw_rgb(st.ptr, C.uint32_t(area.X), C.uint32_t(area.Y), C.uint32_t(area.Width), C.uint32_t(area.Height),
		(*C.uint8_t)(&src[0]), C.uint32_t(len(src)), C.uint32_t(width), C.uint32_t(height),
		C.uint32_t(opts.Fit), C.uint32_t(opts.Mode), C.uint32_t(opts.Background)) == 0 {
		return ErrRange
	}
	return nil
}
