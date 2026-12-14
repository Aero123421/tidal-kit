package main

import (
	"fmt"
	ui "github.com/Aero123421/tidal-kit/bindings/go/v2"
	"math"
)

func row(values []float64) {
	for i, v := range values {
		if i != 0 {
			fmt.Print(",")
		}
		if math.IsNaN(v) {
			v = -1
		}
		fmt.Printf("%.0f", v)
	}
	fmt.Print("\x00")
}
func must[T any](v T, err error) T {
	if err != nil {
		panic(err)
	}
	return v
}
func scalar(v float64, ok bool) float64 {
	if !ok {
		panic("missing value")
	}
	return v
}
func main() {
	x := must(ui.NewScale(ui.ScaleLinear, 1750000000, 1750000100, 0, 600))
	y := must(ui.NewScale(ui.ScaleLog, 1, 10000, 80, 0))
	row([]float64{scalar(x.Project(1750000001)), scalar(x.Project(1750000010)), scalar(x.Invert(60))})
	positions := must(y.ProjectAll([]float64{0, 1, 10, 100, 1000, 10000, 10001, math.NaN()}))
	row(positions)
	row(must(y.InvertAll(positions)))
	rev := must(ui.NewScale(ui.ScaleLog, 100, 1, 0, 100))
	row(must(rev.Ticks(7)))
	time := must(ui.NewScale(ui.ScaleLinear, 1, 5, 8, 0))
	xs := []float64{0, 1, 1, 1, 1, 1, 1, 1, 2, 3, 4, 5, 5, 6}
	ys := []float64{2, 100, 1000, 10, 100, 0, 1, 10, 1, 1e5, 100, math.NaN(), 1, 3}
	var picks, points []float64
	for _, at := range []float64{7, 4, 0} {
		i, ok, err := time.Nearest(xs, at)
		if err != nil || !ok {
			panic("missing row")
		}
		picks = append(picks, float64(i))
	}
	row(picks)
	for _, pt := range must(time.Points(y, xs, ys)) {
		move := 0.
		if pt.Move {
			move = 1
		}
		points = append(points, float64(pt.Index), pt.X, pt.Y, move)
	}
	row(points)
}
