// Independent SDK consumer for widgets_parity.py.
package main

import (
	"fmt"
	"strings"

	ui "github.com/Aero123421/tidal-kit/bindings/go/v2"
)

func check(err error) {
	if err != nil {
		panic(err)
	}
}

func main() {
	picker, err := ui.NewPicker([]string{"Café", "東京", "👩‍💻 海", "波海"})
	check(err)
	defer picker.Close()
	var parser ui.Parser
	for _, b := range []byte("\x1b[200~海\x1b[201~\x1b[B") {
		parser.Feed([]byte{b}, func(e ui.Event) {
			_, err := picker.Handle(e)
			check(err)
		})
	}
	index, ok, err := picker.Selected()
	check(err)
	query, err := picker.Query()
	check(err)
	if !ok || index != 3 || query != "海" {
		panic("paste or navigation failed")
	}

	screen, err := ui.New(1, 1)
	check(err)
	defer screen.Close()
	theme := ui.DefaultTheme()
	for w := 1; w <= 40; w++ {
		for h := 1; h <= 10; h++ {
			check(screen.Resize(w, h))
			area, err := screen.TitledPanel(screen.Area(), "👩‍💻 界", theme)
			check(err)
			columns, err := screen.Columns(area, 1, ui.Percent(40), ui.Flex(1))
			check(err)
			check(picker.Draw(screen, columns[0], true, theme))
			_, err = screen.Markdown(columns[1], "# Résumé\n\n👩‍💻 🍎 **海**\n- e\u0301", 0, theme)
			check(err)
			frame, err := screen.Snapshot()
			check(err)
			rows := strings.Split(frame, "\n")
			if len(rows) != h {
				panic(fmt.Sprintf("%dx%d got %d rows", w, h, len(rows)))
			}
			for _, line := range rows {
				width, err := ui.Width(line)
				check(err)
				if width != w {
					panic(fmt.Sprintf("%dx%d width %d in %q", w, h, width, line))
				}
			}
			fmt.Println(frame)
			_, err = screen.Render()
			check(err)
			same, err := screen.Render()
			check(err)
			if len(same) != 0 {
				panic("unchanged frame emitted bytes")
			}
		}
	}
}
