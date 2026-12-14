//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

import (
	"math"
	"reflect"
	"testing"
)

func mustScale(t testing.TB, kind ScaleKind, d0, d1, r0, r1 float64) Scale {
	t.Helper()
	s, err := NewScale(kind, d0, d1, r0, r1)
	if err != nil {
		t.Fatal(err)
	}
	return s
}

func TestScaleProjectInvert(t *testing.T) {
	y := mustScale(t, ScaleLinear, -5, 5, 90, 10)
	if pos, ok := y.Project(2.5); !ok || pos != 30 {
		t.Fatalf("project: %v %v", pos, ok)
	}
	if v, ok := y.Invert(30); !ok || v != 2.5 {
		t.Fatalf("invert: %v %v", v, ok)
	}
	for _, v := range []float64{math.NaN(), math.Inf(1), math.Inf(-1), -5.01, 90.01} {
		if _, ok := y.Project(v); ok {
			t.Errorf("project accepted %v", v)
		}
		if _, ok := y.Invert(v); ok {
			t.Errorf("invert accepted %v", v)
		}
	}
	for _, kind := range []ScaleKind{ScaleLinear, ScaleLog} {
		const top = math.MaxFloat64
		end := math.Nextafter(top, 0)
		a := mustScale(t, kind, top, end, 0, 1)
		if p, ok := a.Project(end); !ok || p != 1 {
			t.Errorf("adjacent projection: %v %v", p, ok)
		}
		if v, ok := a.Invert(0); !ok || v != top {
			t.Errorf("adjacent inversion: %v %v", v, ok)
		}
		// A small window on timestamps in nanoseconds.
		const origin = 1e18
		x := mustScale(t, kind, origin+512, origin, 0, 4)
		if p, ok := x.Project(origin + 128); !ok || !(math.Abs(p-3) < 1e-13) {
			t.Errorf("large offset: %v %v", p, ok)
		}
		if v, ok := x.Invert(3); !ok || v != origin+128 {
			t.Errorf("inverse large offset: %v %v", v, ok)
		}
	}
}

func TestScaleTicks(t *testing.T) {
	a := mustScale(t, ScaleLinear, 0, 0.6, 10, 20)
	b := mustScale(t, ScaleLog, 100, 1, 0, 60)
	for _, tc := range []struct {
		s     Scale
		limit int
		want  []float64
	}{
		{a, 0, []float64{}},
		{a, 2, []float64{0, 0.6}},
		{a, 4, []float64{0, 0.2, 0.4, 0.6}},
		{b, 1, []float64{100}},
		{b, 3, []float64{100, 10, 1}},
		{b, 7, []float64{100, 50, 20, 10, 5, 2, 1}},
	} {
		if ticks, err := tc.s.Ticks(tc.limit); err != nil || !reflect.DeepEqual(ticks, tc.want) {
			t.Errorf("Ticks(%d) = %v, %v, want %v", tc.limit, ticks, err, tc.want)
		}
	}
	wide := mustScale(t, ScaleLog, math.SmallestNonzeroFloat64, math.MaxFloat64, 1, 0)
	ticks, err := wide.Ticks(math.MaxInt)
	if err != nil || len(ticks) < 2 || cap(ticks) > MaxScaleTicks {
		t.Fatalf("wide ticks: %d %v", len(ticks), err)
	}
	var buf [MaxScaleTicks + 1]float64
	buf[MaxScaleTicks] = -1
	n, err := wide.TicksInto(buf[:])
	if err != nil || n != len(ticks) || !reflect.DeepEqual(buf[:n], ticks) || buf[MaxScaleTicks] != -1 {
		t.Errorf("wide buffer: %d, %v", n, err)
	}
	if _, err := wide.Ticks(-1); err != ErrRange {
		t.Errorf("negative limit: %v", err)
	}
}

func TestScaleBatch(t *testing.T) {
	s := mustScale(t, ScaleLog, 100, 1, 0, 60)
	original := []float64{100, 101, 10, math.NaN(), 1, math.Inf(1), 0}
	positions, err := s.ProjectAll(original)
	if err != nil || len(positions) != len(original) {
		t.Fatalf("batch: %v %v", positions, err)
	}
	if positions[0] != 0 || !(math.Abs(positions[2]-30) < 1e-12) || positions[4] != 60 {
		t.Errorf("projection: %v", positions)
	}
	if !math.IsNaN(positions[3]) {
		t.Errorf("mapped NaN to %v", positions[3])
	}
	positions[3] = -1 // Outside the display range.
	recovered, err := s.InvertAll(positions)
	if err != nil || len(recovered) != len(original) || recovered[0] != 100 ||
		!(math.Abs(recovered[2]-10) < 1e-12) || recovered[4] != 1 {
		t.Fatalf("inverse: %v %v", recovered, err)
	}
	for _, i := range []int{1, 3, 5, 6} {
		if !math.IsNaN(recovered[i]) || (i != 3 && !math.IsNaN(positions[i])) {
			t.Errorf("gap %d: %v %v", i, positions, recovered)
		}
	}
	buf := []float64{1, 100, 99}
	if err := s.ProjectInto(buf[:2], buf); err != nil || !reflect.DeepEqual(buf, []float64{60, 0, 99}) {
		t.Fatalf("in-place: %v %v", buf, err)
	}
	if err := s.InvertInto(buf[:2], buf[:2]); err != nil || !reflect.DeepEqual(buf, []float64{1, 100, 99}) {
		t.Errorf("in-place inverse: %v %v", buf, err)
	}
	if err := s.ProjectInto(nil, nil); err != nil {
		t.Error(err)
	}
	if s.ProjectInto(buf[:2], buf[1:]) != ErrRange || s.InvertInto(buf[1:], buf[:2]) != ErrRange ||
		s.ProjectInto(buf, buf[:2]) != ErrRange || !reflect.DeepEqual(buf, []float64{1, 100, 99}) {
		t.Errorf("invalid buffers: %v", buf)
	}
	huge := make([]float64, MaxScaleSamples+1)
	huge[MaxScaleSamples-1] = 1
	if err := s.ProjectInto(huge[:MaxScaleSamples], huge); err != nil || huge[MaxScaleSamples-1] != 60 || huge[MaxScaleSamples] != 0 {
		t.Errorf("maximum batch: %v", err)
	}
	if _, err := s.ProjectAll(huge); err != ErrRange || s.InvertInto(huge, huge) != ErrRange {
		t.Error("accepted oversized batch")
	}
}

func TestScaleInvalid(t *testing.T) {
	for _, args := range []struct {
		kind       ScaleKind
		a, b, c, d float64
	}{
		{2, 0, 1, 0, 1}, {ScaleLog, 0, 1, 0, 1}, {ScaleLog, 1, -1, 0, 1},
		{ScaleLinear, 0, 0, 0, 1}, {ScaleLinear, 1, 2, 1, 1},
		{ScaleLinear, math.NaN(), 2, 0, 1}, {ScaleLog, 1, 2, 0, math.Inf(-1)},
	} {
		if _, err := NewScale(args.kind, args.a, args.b, args.c, args.d); err != ErrRange {
			t.Errorf("NewScale(%v): %v", args, err)
		}
	}
	var zero Scale
	dst := []float64{42}
	if _, ok := zero.Project(0); ok {
		t.Error("zero scale accepted")
	}
	if n, err := zero.TicksInto(dst); n != 0 || err != ErrRange || dst[0] != 42 {
		t.Errorf("ticks: %v %v %v", n, err, dst)
	}
	if zero.ProjectInto([]float64{0}, dst) != ErrRange || dst[0] != 42 {
		t.Errorf("invalid batch: %v", dst)
	}
}

func BenchmarkScaleProjectInto(b *testing.B) {
	const count = 65536
	s := mustScale(b, ScaleLinear, count, 0, 0, 1023)
	src, dst := make([]float64, count), make([]float64, count)
	for i := range src {
		src[i] = float64(i)
	}
	b.ReportAllocs()
	b.SetBytes(count * 8)
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		if err := s.ProjectInto(src, dst); err != nil {
			b.Fatal(err)
		}
	}
}

func TestScaleNearest(t *testing.T) {
	x := mustScale(t, ScaleLog, 1, 100, 100, 0)
	xs := []float64{0, 1, 1, 100, 200}
	for _, tc := range []struct {
		pos   float64
		index int
		ok    bool
	}{
		{100, 1, true}, {50, 1, true}, {49, 3, true}, {0, 3, true}, {101, 0, false}, {math.NaN(), 0, false},
	} {
		i, ok, err := x.Nearest(xs, tc.pos)
		if err != nil || ok != tc.ok || i != tc.index {
			t.Errorf("nearest %v = %d, %t, %v", tc.pos, i, ok, err)
		}
	}
	for _, off := range [][]float64{nil, {0}, {200}} {
		if _, ok, err := x.Nearest(off, 50); ok || err != nil {
			t.Errorf("off-screen: %t, %v", ok, err)
		}
	}
}

func TestScaleSeriesPoints(t *testing.T) {
	x := mustScale(t, ScaleLinear, 4, 0, 0, 4)
	y := mustScale(t, ScaleLinear, 0, 10, 10, 0)
	xs := []float64{-1, 0, 0, 0, 0, 0, 0, 1, 2, 3, 4, 5}
	ys := []float64{0, 4, 6, 10, math.NaN(), 0, 8, 3, 11, 2, math.Inf(1), 5}
	// The maximum comes before the minimum. Keep source order and do
	// not reconnect the two sides of a gap within a column.
	want := []SeriesPoint{
		{4, 6, 1, true}, {4, 0, 3, false}, {4, 10, 5, true}, {4, 2, 6, false}, {3, 7, 7, false}, {1, 8, 9, true},
	}
	got, err := x.Points(y, xs, ys)
	if err != nil || !reflect.DeepEqual(got, want) {
		t.Fatalf("points: %+v %v", got, err)
	}
	var buf SeriesBuffer
	all := make([]float64, 2049)
	for i := range all {
		all[i] = float64(i)
	}
	axis := mustScale(t, ScaleLinear, 0, 2048, 0, 2048)
	dense, err := axis.PointsInto(axis, all, all, &buf)
	if err != nil || len(dense) != len(all) {
		t.Fatalf("retry: %d %v", len(dense), err)
	}
	for i, p := range dense {
		if p != (SeriesPoint{float64(i), float64(i), i, i == 0}) {
			t.Fatalf("row %d: %+v", i, p)
		}
	}
	fewer, err := x.PointsInto(y, xs, ys, &buf)
	if err != nil || !reflect.DeepEqual(fewer, want) {
		t.Fatalf("reuse: %+v %v", fewer, err)
	}
	if none, err := x.PointsInto(y, nil, nil, &buf); err != nil || len(none) != 0 {
		t.Fatal(none, err)
	}
}

func TestScaleSeriesInvalid(t *testing.T) {
	axis := mustScale(t, ScaleLinear, 0, 1, 0, 1)
	for _, xs := range [][]float64{{2, 1}, {0, math.NaN()}, {math.Inf(-1)}, make([]float64, MaxScaleSamples+1)} {
		if _, _, err := axis.Nearest(xs, 0); err != ErrRange {
			t.Errorf("bad x in nearest: %v", err)
		}
		if _, err := axis.Points(axis, xs, xs); err != ErrRange {
			t.Errorf("bad x in points: %v", err)
		}
	}
	if _, err := axis.Points(Scale{}, nil, nil); err != ErrRange {
		t.Errorf("invalid y: %v", err)
	}
	if _, err := axis.Points(axis, []float64{1}, nil); err != ErrRange {
		t.Errorf("mismatched lengths: %v", err)
	}
	if _, err := axis.PointsInto(axis, nil, nil, nil); err != ErrRange {
		t.Errorf("nil buffer: %v", err)
	}
}

func BenchmarkScalePointsInto(b *testing.B) {
	x := mustScale(b, ScaleLinear, 0, MaxScaleSamples, 0, 159)
	y := mustScale(b, ScaleLinear, 0, 127, 63, 0)
	xs, ys := make([]float64, MaxScaleSamples), make([]float64, MaxScaleSamples)
	for i := range xs {
		xs[i] = float64(i)
		ys[i] = float64(i % 128)
	}
	var buf SeriesBuffer
	points, err := x.PointsInto(y, xs, ys, &buf)
	if err != nil || len(points) < 160 || len(points) > 640 {
		b.Fatal(len(points), err)
	}
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		if _, err := x.PointsInto(y, xs, ys, &buf); err != nil {
			b.Fatal(err)
		}
	}
}
