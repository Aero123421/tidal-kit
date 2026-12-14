//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

/*
#include <tidal.h>

// Return by value to keep output arrays on the C stack.
typedef struct { double values[3]; uint32_t ok; } go_oklch_result;
static go_oklch_result go_oklch_from_rgb(uint32_t rgb) {
    go_oklch_result out = {0};
    out.ok = tidal_oklch_from_rgb(rgb, out.values);
    return out;
}

typedef struct { uint32_t values[2], ok; } go_indexed_result;
static go_indexed_result go_indexed_color(uint32_t rgb) {
    go_indexed_result out = {0};
    out.ok = tidal_indexed_color(rgb, out.values);
    return out;
}
*/
import "C"

// OKLCH describes a color by perceptual lightness L in [0,1], nonnegative
// chroma C in OKLab units and hue H in degrees. Hue wraps every 360 degrees.
type OKLCH struct{ L, C, H float64 }

// OKLCHFromRGB converts packed sRGB to OKLCH. Hue is in [0,360). Grays
// have zero chroma and hue. Values above 0xffffff return ErrRange.
func OKLCHFromRGB(rgb Color) (OKLCH, error) {
	out := C.go_oklch_from_rgb(C.uint32_t(rgb))
	if out.ok != 1 {
		return OKLCH{}, ErrRange
	}
	return OKLCH{float64(out.values[0]), float64(out.values[1]), float64(out.values[2])}, nil
}

// RGB converts to packed sRGB, reducing chroma as needed to preserve
// lightness and hue. Nonfinite components become zero. Lightness is
// clamped to [0,1] and negative chroma becomes zero.
func (v OKLCH) RGB() Color {
	return Color(C.tidal_oklch_to_rgb(C.double(v.L), C.double(v.C), C.double(v.H)))
}

// InGamut reports whether v fits in sRGB before any adjustment. Invalid
// lightness, negative chroma and nonfinite components return false.
func (v OKLCH) InGamut() bool {
	return C.tidal_oklch_in_gamut(C.double(v.L), C.double(v.C), C.double(v.H)) == 1
}

// MaxChroma returns the first sRGB boundary as chroma increases from
// zero at lightness l and hue h in degrees. This gives a continuous slider
// range. Some blues fit beyond that range, so use InGamut to test a color.
// Returns zero unless 0 < l < 1. Nonfinite hue is treated as zero.
func MaxChroma(l, h float64) float64 {
	return float64(C.tidal_oklch_max_chroma(C.double(l), C.double(h)))
}

// IndexedColor returns the xterm palette index (16..255) and corresponding
// sRGB color used by the Indexed renderer. It assumes the standard palette.
// Values above 0xffffff return ErrRange.
func IndexedColor(rgb Color) (index int, mapped Color, err error) {
	out := C.go_indexed_color(C.uint32_t(rgb))
	if out.ok != 1 {
		return 0, 0, ErrRange
	}
	return int(out.values[0]), Color(out.values[1]), nil
}
