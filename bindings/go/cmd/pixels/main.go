//go:build tidal_pixels && cgo && (linux || darwin)

// Command pixels explores a simulated tide cycle with the arrow keys.
package main

import (
	"flag"
	"fmt"
	"image"
	"image/png"
	"io"
	"log"
	"math"
	"os"
	"strings"

	"github.com/Aero123421/tidal-kit/bindings/go/v2"
)

const (
	width   = 640
	height  = 240
	columns = 80
	rows    = 15
)

type chart struct {
	p    *tidal.PixelSurface
	hour int
}

func (c *chart) Event(e tidal.Event) tidal.Action {
	if e.Kind != tidal.Key {
		return tidal.Ignore
	}
	switch e.Code {
	case tidal.Left:
		c.hour = (c.hour + 23) % 24
	case tidal.Right:
		c.hour = (c.hour + 1) % 24
	case tidal.Escape:
		return tidal.Quit
	default:
		return tidal.Ignore
	}
	return tidal.Redraw
}

// Synthetic data for one day, in meters.
func tide(hour float64) float64 {
	return 1.5 + math.Cos((hour-3)*math.Pi/6) + 0.25*math.Sin(hour*math.Pi/12)
}

func (c *chart) label() string {
	return fmt.Sprintf("Simulated tide     %02d:00     %.2f m", c.hour, tide(float64(c.hour)))
}

// Center each hourly sample in its slot.
func hourX(hour int) float32 { return (float32(hour) + 0.5) * width / 24 }

func (c *chart) paint() error {
	p := c.p
	if err := p.Gradient(tidal.PixelRect{Width: width, Height: height}, 0, 0x0e152d, 0x224265, 255); err != nil {
		return err
	}
	for hour := 0; hour < 24; hour += 3 {
		x := hourX(hour)
		if err := p.Line(x, 48, x, height, 1, 0xa4dafa, 45); err != nil {
			return err
		}
	}
	// Leave headroom for the title. Clip the fill to the plotted curve.
	level := func(hour float64) float32 { return height - 38 - 48*float32(tide(hour)) }
	for x := 0; x < width; x++ {
		y := level(24*float64(x)/width - 0.5)
		bar := tidal.PixelRect{X: float32(x), Y: y, Width: 1, Height: height - y}
		if err := p.Gradient(bar, 0, 0x64efdd, 0x1851af, 255); err != nil {
			return err
		}
	}
	x, y := hourX(c.hour), level(float64(c.hour))
	if err := p.Line(x, 48, x, height-28, 6, 0xffdc96, 220); err != nil {
		return err
	}
	if err := p.Glow(x, y, 32, 0xffbc5f, 215); err != nil {
		return err
	}
	return p.Circle(x, y, 8, 0xffefbf, 255)
}

// Draw reuses the same RGB allocation on every frame. Real cell text stays
// legible even on small terminals and is part of the normal frame diff.
func (c *chart) Draw(s *tidal.Surface) error {
	if err := c.paint(); err != nil {
		return err
	}
	if err := c.p.DrawTo(s, s.Area(), tidal.ImageOptions{Fit: tidal.ImageStretch}); err != nil {
		return err
	}
	w, h := s.Size()
	style := tidal.Style{FG: 0xffefbf, BG: 0x0e152d}
	if err := s.Fill(0, 0, w, 1, ' ', style); err != nil {
		return err
	}
	if _, err := s.Text(0, 0, c.label()+"     Left/Right  hour     Esc  quit", style); err != nil {
		return err
	}
	if w >= 48 && h >= 6 {
		if err := s.Fill(0, h-1, w, 1, ' ', style); err != nil {
			return err
		}
		for hour := 0; hour < 24; hour += 3 {
			if _, err := s.Text(hour*w/24, h-1, fmt.Sprintf("%02d:00", hour), style); err != nil {
				return err
			}
		}
	}
	return nil
}

func (c *chart) snapshot(w io.Writer) error {
	s, err := tidal.New(columns, rows)
	if err != nil {
		return err
	}
	defer s.Close()
	if err := s.SetMode(tidal.Mono); err != nil {
		return err
	}
	if err := c.Draw(s); err != nil {
		return err
	}
	text, err := s.Snapshot()
	if err != nil {
		return err
	}
	_, err = fmt.Fprintln(w, text)
	return err
}

func writePNG(p *tidal.PixelSurface, w io.Writer) error {
	rgb, err := p.RGB()
	if err != nil {
		return err
	}
	width, height := p.Size()
	img := image.NewRGBA(image.Rect(0, 0, width, height))
	for i, j := 0, 0; i < len(rgb); i, j = i+3, j+4 {
		copy(img.Pix[j:j+3], rgb[i:i+3])
		img.Pix[j+3] = 255
	}
	return png.Encode(w, img)
}

func run() error {
	snapshot := flag.Bool("snapshot", false, "print a plain-text preview")
	path := flag.String("png", "", "save a new PNG file")
	kitty := flag.Bool("kitty", false, "emit a Kitty image at the cursor (compatible terminals only)")
	flag.Parse()
	if flag.NArg() != 0 || (*snapshot && (*path != "" || *kitty)) || (*kitty && *path != "") {
		return fmt.Errorf("choose at most one of --snapshot, --png FILE or --kitty")
	}
	p, err := tidal.NewPixelSurface(width, height)
	if err != nil {
		return err
	}
	defer p.Close()
	c := chart{p: p, hour: 9}
	if *snapshot {
		return c.snapshot(os.Stdout)
	}
	if *path == "" && !*kitty {
		return tidal.Run(&c, tidal.Options{})
	}

	// For pixel output, draw the title into the image itself.
	if err := c.paint(); err != nil {
		return err
	}
	if _, err := p.Text(20, 14, c.label(), tidal.PixelFont{Size: 22, Bold: true}, 0xffefbf, 255); err != nil {
		return err
	}
	for hour := 0; hour < 24; hour += 3 {
		if _, err := p.Text(hourX(hour)-9, height-22, fmt.Sprintf("%02d", hour), tidal.PixelFont{Size: 15, Bold: true}, 0xffffff, 255); err != nil {
			return err
		}
	}
	if *kitty {
		data, err := p.Kitty(uint32(os.Getpid()), columns, rows)
		if err != nil {
			return err
		}
		// Reserve space even if the shell prompt is on the bottom row.
		if _, err = fmt.Printf("%s\r\x1b[%dA", strings.Repeat("\n", rows), rows); err != nil {
			return err
		}
		if _, err = os.Stdout.Write(data); err != nil {
			return err
		}
		// Kitty keeps the cursor in place. Move the shell prompt below the image.
		_, err = fmt.Printf("\x1b[%dB\r", rows)
		return err
	}
	out, err := os.OpenFile(*path, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0644)
	if err != nil {
		return err
	}
	if err := writePNG(p, out); err != nil {
		_ = out.Close()
		return err
	}
	return out.Close()
}

func main() {
	if err := run(); err != nil {
		log.Fatal(err)
	}
}
