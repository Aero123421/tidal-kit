//go:build tidal_pixels && cgo && (linux || darwin || (windows && amd64))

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
	"strconv"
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
	p      *tidal.PixelSurface
	hour   int
	images tidal.ImageProtocol
	mono   bool
}

func (c *chart) ImageProtocol() tidal.ImageProtocol { return c.images }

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

// Allocate only when a chart is visible. Preserve the pixel buffer between
// frames, including resizes that leave the recommended raster unchanged.
func (c *chart) sizeRaster(w, h int) error {
	if c.p == nil {
		var err error
		c.p, err = tidal.NewPixelSurface(w, h)
		return err
	}
	if oldW, oldH := c.p.Size(); oldW != w || oldH != h {
		return c.p.Resize(w, h)
	}
	return nil
}

func (c *chart) close() {
	if c.p != nil {
		_ = c.p.Close()
	}
}

// Center each hourly sample in its slot.
func hourX(hour, w int) float32 { return (float32(hour) + 0.5) * float32(w) / 24 }

type plotStyle struct {
	top, bottom          float32
	baseline, perMeter   float32
	grid, cursor, radius float32
}

// The interactive pane has no baked-in labels. Fit the tide range to
// its height, keeping one radius on both axes and room at the end hours.
func paneStyle(w, h int) plotStyle {
	radius := math.Max(4, float64(h)/24)
	radius = math.Min(radius, math.Min(float64(w)/48, float64(h)/10))
	radius = math.Max(1, math.Min(radius, 16))
	return plotStyle{
		bottom: float32(h), baseline: .96 * float32(h), perMeter: .32 * float32(h),
		grid:   float32(math.Max(1, radius/8)),
		cursor: float32(math.Max(1, radius*.75)),
		radius: float32(radius),
	}
}

func (c *chart) paint(style plotStyle) error {
	p := c.p
	w, h := p.Size()
	height := float32(h)
	if err := p.Gradient(tidal.PixelRect{Width: float32(w), Height: height}, 0, 0x0e152d, 0x224265, 255); err != nil {
		return err
	}
	for hour := 0; hour < 24; hour += 3 {
		x := hourX(hour, w)
		if err := p.Line(x, style.top, x, height, style.grid, 0xa4dafa, 45); err != nil {
			return err
		}
	}
	// Fill the area under the plotted curve one pixel column at a time.
	level := func(hour float64) float32 { return style.baseline - style.perMeter*float32(tide(hour)) }
	for x := 0; x < w; x++ {
		y := level(24*float64(x)/float64(w) - 0.5)
		bar := tidal.PixelRect{X: float32(x), Y: y, Width: 1, Height: height - y}
		if err := p.Gradient(bar, 0, 0x64efdd, 0x1851af, 255); err != nil {
			return err
		}
	}
	x, y := hourX(c.hour, w), level(float64(c.hour))
	if err := p.Line(x, style.top, x, style.bottom, style.cursor, 0xffdc96, 220); err != nil {
		return err
	}
	if err := p.Glow(x, y, 4*style.radius, 0xffbc5f, 215); err != nil {
		return err
	}
	return p.Circle(x, y, style.radius, 0xffefbf, 255)
}

// Keep complete controls alongside the reading, or move them to a second
// row when the chart has enough height. All labels here are single-cell ASCII.
func (c *chart) header(w, h int) []string {
	reading := fmt.Sprintf("%02d:00  %.2f m", c.hour, tide(float64(c.hour)))
	title := "Simulated tide  " + reading
	controls := "Left/Right hour  Esc quit"
	wide := c.label() + "     Left/Right  hour     Esc  quit"
	switch {
	case w >= len(wide):
		return []string{wide}
	case w >= len(title)+2+len(controls):
		return []string{title + strings.Repeat(" ", w-len(title)-len(controls)) + controls}
	case w >= 20 && h >= 6:
		if w < len(title) {
			title = "Tide  " + reading
		}
		if w < len(controls) {
			controls = "Left/Right  Esc quit"
		}
		return []string{title, controls}
	}
	for _, line := range []string{
		reading + "  Arrows  Esc quit", reading + "  Esc quit", reading + "  Esc",
		fmt.Sprintf("%02d:00  Esc quit", c.hour), "Esc quit", "Esc",
	} {
		if len(line) <= w {
			return []string{line}
		}
	}
	return []string{"~"}
}

func (c *chart) drawPane(s *tidal.Surface, area tidal.Rect) error {
	size, visible, err := s.MeasureImage(area)
	if err != nil || !visible {
		return err
	}
	w, h := size.RasterWidth, size.RasterHeight
	if err := c.sizeRaster(w, h); err != nil {
		return err
	}
	if err := c.paint(paneStyle(w, h)); err != nil {
		return err
	}
	return c.p.DrawTo(s, area, tidal.ImageOptions{Fit: tidal.ImageStretch})
}

// Draw keeps labels in terminal cells so small panes stay legible.
func (c *chart) Draw(s *tidal.Surface) error {
	if c.mono {
		if err := s.SetMode(tidal.Mono); err != nil {
			return err
		}
	}
	// Reserve separate rows so the title and axis never cover the plot.
	w, h := s.Size()
	header := c.header(w, h)
	area := tidal.Rect{Y: len(header), Width: w, Height: h - len(header)}
	showAxis := w >= 24 && h >= 6
	if showAxis {
		area.Height--
	}
	if err := c.drawPane(s, area); err != nil {
		return err
	}
	style := tidal.Style{FG: 0xffefbf, BG: 0x0e152d}
	if err := s.Fill(0, 0, w, len(header), ' ', style); err != nil {
		return err
	}
	for row, line := range header {
		if _, err := s.Text(0, row, line, style); err != nil {
			return err
		}
	}
	if showAxis {
		if err := s.Fill(0, h-1, w, 1, ' ', style); err != nil {
			return err
		}
		ticks := [...]string{"00:00", "03:00", "06:00", "09:00", "12:00", "15:00", "18:00", "21:00"}
		for i, tick := range ticks {
			if w < 48 && i%2 != 0 {
				continue
			}
			if _, err := s.Text(i*w/len(ticks), h-1, tick, style); err != nil {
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

func (c *chart) paintExport() error {
	// For pixel output, draw the title into the image itself.
	if err := c.sizeRaster(width, height); err != nil {
		return err
	}
	p := c.p
	style := plotStyle{top: 48, bottom: height - 28, baseline: height - 38, perMeter: 48, grid: 1, cursor: 6, radius: 8}
	if err := c.paint(style); err != nil {
		return err
	}
	if _, err := p.Text(20, 14, c.label(), tidal.PixelFont{Size: 22, Bold: true}, 0xffefbf, 255); err != nil {
		return err
	}
	for hour := 0; hour < 24; hour += 3 {
		if _, err := p.Text(hourX(hour, width)-9, height-22, fmt.Sprintf("%02d", hour), tidal.PixelFont{Size: 15, Bold: true}, 0xffffff, 255); err != nil {
			return err
		}
	}
	return nil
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

// Only implement SixelCell for an explicit override. Plain --images=sixel
// leaves measurement to the terminal backend.
type sizedChart struct {
	*chart
	cellWidth, cellHeight int
}

func (c sizedChart) SixelCell() (int, int) { return c.cellWidth, c.cellHeight }

func (c *chart) configureImages(name string) (tidal.App, error) {
	switch name {
	case "auto":
		c.images = tidal.ImagesAuto
	case "cells":
		c.images = tidal.ImagesCells
	case "kitty":
		c.images = tidal.ImagesKitty
	case "sixel":
		c.images = tidal.ImagesSixel
	default:
		size, ok := strings.CutPrefix(name, "sixel:")
		if !ok {
			return nil, fmt.Errorf("--images must be auto, cells, kitty, sixel or sixel:WxH")
		}
		width, height, _ := strings.Cut(size, "x")
		w, errW := strconv.ParseUint(width, 10, 16)
		h, errH := strconv.ParseUint(height, 10, 16)
		if errW != nil || errH != nil || w < 1 || h < 1 || w > 256 || h > 256 {
			return nil, fmt.Errorf("expected --images=sixel:WxH with cell dimensions in 1..256 pixels")
		}
		c.images = tidal.ImagesSixel
		return sizedChart{c, int(w), int(h)}, nil
	}
	return c, nil
}

func run() error {
	snapshot := flag.Bool("snapshot", false, "print a plain-text preview")
	path := flag.String("png", "", "save a new PNG file")
	kitty := flag.Bool("kitty", false, "emit a Kitty image at the cursor (compatible terminals only)")
	images := flag.String("images", "auto", "interactive protocol: auto, cells, kitty, sixel or sixel:WxH (known cell size in pixels)")
	mono := flag.Bool("mono", false, "use monochrome terminal cells")
	flag.Parse()
	if flag.NArg() != 0 || (*snapshot && (*path != "" || *kitty)) || (*kitty && *path != "") {
		return fmt.Errorf("choose at most one of --snapshot, --png FILE or --kitty")
	}
	if (*images != "auto" || *mono) && (*path != "" || *kitty || *snapshot) {
		return fmt.Errorf("--images and --mono apply only to the interactive chart")
	}
	c := chart{hour: 9, mono: *mono}
	defer c.close()
	app, err := c.configureImages(*images)
	if err != nil {
		return err
	}
	if *snapshot {
		return c.snapshot(os.Stdout)
	}
	if *path == "" && !*kitty {
		return tidal.RunCLI(app, tidal.Options{})
	}

	if err := c.paintExport(); err != nil {
		return err
	}
	p := c.p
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
