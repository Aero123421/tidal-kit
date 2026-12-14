//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

import (
	"bytes"
	"fmt"
	"math"
	"testing"
)

func ExampleOKLCH_RGB() {
	yellow := OKLCH{L: 0.6, C: 0.2, H: 90}
	fmt.Printf("in gamut: %t, mapped: #%06x\n", yellow.InGamut(), yellow.RGB())
	// Output: in gamut: false, mapped: #9d7c00
}

func TestOKLCHFromRGB(t *testing.T) {
	for _, tc := range []struct {
		rgb  Color
		want OKLCH
	}{
		{0xff0000, OKLCH{0.62795536, 0.25768331, 29.233885}},
		{0x00ff00, OKLCH{0.86643961, 0.29482724, 142.495339}},
		{0x0000ff, OKLCH{0.45201372, 0.31321437, 264.052021}},
	} {
		got, err := OKLCHFromRGB(tc.rgb)
		check(t, err)
		if math.Abs(got.L-tc.want.L) > 1e-7 || math.Abs(got.C-tc.want.C) > 1e-7 || math.Abs(got.H-tc.want.H) > 1e-5 ||
			!got.InGamut() || got.RGB() != tc.rgb {
			t.Errorf("#%06x: got %+v, want %+v", tc.rgb, got, tc.want)
		}
	}
	for i := 0; i <= 255; i++ {
		rgb := Color(i) * 0x010101
		gray, err := OKLCHFromRGB(rgb)
		check(t, err)
		if gray.C != 0 || gray.H != 0 || !gray.InGamut() || gray.RGB() != rgb {
			t.Fatalf("#%06x: %+v", rgb, gray)
		}
	}
	if got, err := OKLCHFromRGB(0x1000000); err != ErrRange || got != (OKLCH{}) {
		t.Fatal(got, err)
	}
}

func TestOKLCHGamut(t *testing.T) {
	for _, h := range []float64{-270, 90, 450} {
		edge := MaxChroma(0.6, h)
		v := OKLCH{0.6, edge, h}
		if math.Abs(edge-0.12261436) > 1e-7 || !v.InGamut() {
			t.Fatal(v)
		}
		v.C = 0.2
		if v.InGamut() || v.RGB() != 0x9d7c00 {
			t.Fatalf("%+v mapped to #%06x", v, v.RGB())
		}
	}
	// Pure blue fits beyond a short gap on the same constant-hue ray.
	blue, err := OKLCHFromRGB(0x0000ff)
	check(t, err)
	if limit := MaxChroma(blue.L, blue.H); limit >= 0.28 || !blue.InGamut() {
		t.Fatal(blue, limit)
	}
	blue.C = 0.28
	if blue.InGamut() || blue.RGB() != 0x0031e5 {
		t.Fatal(blue, blue.RGB())
	}
	blue.C = 0.33
	if blue.InGamut() || blue.RGB() != 0x0000ff {
		t.Fatal(blue, blue.RGB())
	}
}

func TestOKLCHExtremes(t *testing.T) {
	wantMapped := func(color OKLCH, want Color) {
		t.Helper()
		if color.InGamut() || color.RGB() != want {
			t.Fatalf("%+v: got #%06x, want #%06x", color, color.RGB(), want)
		}
	}
	wantMapped(OKLCH{2, 0.2, 90}, 0xffffff)
	wantMapped(OKLCH{0.5, -1, 90}, 0x636363)
	for _, v := range []float64{math.NaN(), math.Inf(-1), math.Inf(1)} {
		wantMapped(OKLCH{v, 0.1, 90}, 0)
		wantMapped(OKLCH{0.5, v, 90}, 0x636363)
		wantMapped(OKLCH{0.6, 0.1, v}, OKLCH{0.6, 0.1, 0}.RGB())
		if MaxChroma(v, 90) != 0 || MaxChroma(0.6, v) != MaxChroma(0.6, 0) {
			t.Fatal(v)
		}
	}
}

func TestIndexedColor(t *testing.T) {
	s := surface(t)
	check(t, s.SetMode(Indexed))
	for _, tc := range []struct {
		rgb    Color
		index  int
		mapped Color
	}{
		{0, 16, 0}, {0xffffff, 231, 0xffffff}, {0xff0000, 196, 0xff0000},
		{0x101321, 233, 0x121212}, {0x0d0d0d, 232, 0x080808}, {0x9d7c00, 136, 0xaf8700},
	} {
		index, mapped, err := IndexedColor(tc.rgb)
		if err != nil || index != tc.index || mapped != tc.mapped {
			t.Fatal(tc, index, mapped, err)
		}
		_, err = s.Text(0, 0, "X", Style{FG: tc.rgb})
		check(t, err)
		if output := frame(t, s); !bytes.Contains(output, []byte(fmt.Sprintf("38;5;%d;", index))) {
			t.Fatalf("#%06x: %q", tc.rgb, output)
		}
	}
	if i, c, err := IndexedColor(math.MaxUint32); i != 0 || c != 0 || err != ErrRange {
		t.Fatal(i, c, err)
	}
}
