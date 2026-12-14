package main

import (
	"fmt"
	"strings"

	"github.com/Aero123421/tidal-kit/bindings/go/v2"
)

type app struct {
	pixels *tidal.PixelSurface
	state  rune
}

func (*app) ImageProtocol() tidal.ImageProtocol { return tidal.ImagesKitty }

func (a *app) Event(e tidal.Event) tidal.Action {
	if e.Kind != tidal.Key {
		return tidal.Ignore
	}
	a.state = e.Rune
	return tidal.Redraw
}

func (a *app) Draw(s *tidal.Surface) error {
	if err := s.Clear(0); err != nil {
		return err
	}
	label := "Save"
	if a.state == 'u' {
		label = "保存"
	}
	w, _ := s.Size()
	area := tidal.Rect{X: 2, Y: 1, Width: w - 4, Height: 1}
	items := []tidal.Hint{{Key: "S", Label: label}, {Key: "?", Label: "Help"}}
	primary, trailing := 0, 1
	bar, err := a.pixels.PresentHintBar(s, area, items, tidal.HintBarOptions{
		Variant: tidal.HintSegmented, Primary: &primary, Trailing: &trailing, Pressed: &trailing,
	})
	if err != nil {
		return err
	}
	text, err := s.Snapshot()
	if err != nil {
		return err
	}
	if bar.Background != tidal.DefaultTheme().Selected || bar.Shown != 2 || !strings.Contains(text, label) {
		return fmt.Errorf("missing shortcut")
	}
	if a.state == 'm' {
		_, err = s.Text(24, 1, "Menu", tidal.Style{FG: 0xffffff})
	}
	return err
}

func main() {
	pixels, err := tidal.NewPixelSurface(1, 1)
	if err != nil {
		panic(err)
	}
	defer pixels.Close()
	if err := tidal.Run(&app{pixels: pixels}, tidal.Options{}); err != nil {
		panic(err)
	}
}
