//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

/*
#include <tidal.h>
*/
import "C"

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

// DrawRGB fits a tightly packed RGB24 image into area after clipping to the
// grid. Source dimensions are 1..8192 each with at most 16,777,216 pixels.
// The call borrows exactly 3*width*height bytes in R,G,B row order. It needs
// only the core library. In Run with ImagesAuto or ImagesKitty, draw the
// image again each frame and keep text outside area to allow a pixel pane.
// Obscured images, monochrome output and headless screens use cells.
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
