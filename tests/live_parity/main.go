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

func main() {
	ui, err := t.New(12, 3)
	check(err)
	defer ui.Close()
	emit := func(f t.LiveFrame) {
		data, err := ui.RenderLive(f)
		check(err)
		_, err = os.Stdout.Write(append(data, 0))
		check(err)
	}
	style := t.Style{FG: 0x77ffcc, BG: 0x101520}
	const log = "✓\x1b[2J\n名"
	_, err = ui.Text(0, 0, "海 e\u0301", style)
	check(err)
	emit(t.LiveFrame{Action: t.LiveUpdate})
	emit(t.LiveFrame{Action: t.LiveUpdate})
	emit(t.LiveFrame{Action: t.LiveLog, Text: log})

	_, err = ui.Text(1, 2, "15%", style)
	check(err)
	emit(t.LiveFrame{Action: t.LiveUpdate, Plain: true})
	emit(t.LiveFrame{Action: t.LiveClear, Plain: true})
	emit(t.LiveFrame{Action: t.LiveLog, Text: log, Plain: true})
	emit(t.LiveFrame{Action: t.LiveFinish, Plain: true})
	emit(t.LiveFrame{Action: t.LiveUpdate})

	check(ui.Resize(8, 1))
	_, err = ui.Text(0, 0, "完了", style)
	check(err)
	emit(t.LiveFrame{Action: t.LiveUpdate})
	emit(t.LiveFrame{Action: t.LiveClear})
	emit(t.LiveFrame{Action: t.LiveClear})
	emit(t.LiveFrame{Action: t.LiveFinish})
	emit(t.LiveFrame{Action: t.LiveClear})
}
