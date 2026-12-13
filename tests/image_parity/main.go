package main

import (
	"os"

	t "github.com/Aero123421/tidal-kit/bindings/go/v2"
)

func check(err error) {
	if err != nil {
		panic(err)
	}
}

func emit(data []byte, err error) {
	check(err)
	_, err = os.Stdout.Write(data)
	check(err)
}

func main() {
	p, err := t.NewPixelSurface(13, 7)
	check(err)
	defer p.Close()
	check(p.Gradient(t.PixelRect{0, 0, 13, 7}, 0, 0x123456, 0x341142, 255))
	check(p.Clip(t.PixelRect{2, 1, 9, 5}, func() error {
		check(p.Rect(t.PixelRect{0, 2, 8, 5}, 2, 0x20cf95, 170))
		return p.Line(1, 6, 10, 0, 1.5, 0xffcc66, 204)
	}))
	check(p.Circle(10, 4, 2, 0x759bff, 180))
	check(p.Pixel(12, 0, 0xff0099, 255))
	rgb, err := p.RGB()
	emit(rgb, err)

	area := t.Rect{2, 1, 12, 7}
	for _, fit := range []t.ImageFit{t.ImageContain, t.ImageStretch, t.ImageCover} {
		for i, mode := range []t.ImageMode{t.ImageQuadrants, t.ImageHalf, t.ImageMono, t.ImageQuadrants} {
			ui, err := t.New(10, 5)
			check(err)
			if i == 3 {
				check(ui.SetMode(t.Mono))
			}
			opts := t.ImageOptions{Fit: fit, Mode: mode, Background: 0x345678}
			check(p.DrawTo(ui, area, opts))
			text, err := ui.Snapshot()
			emit([]byte(text+"\x00"), err)
			emit(ui.Render())
			emit([]byte{0}, nil)
			check(ui.DrawRGB(area, rgb, 13, 7, opts))
			idle, err := ui.Render()
			check(err)
			if len(idle) != 0 {
				panic("unexpected redraw")
			}
			check(ui.Close())
		}
	}
}
