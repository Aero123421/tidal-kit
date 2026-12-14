package main

import (
	"fmt"
	"log"

	"github.com/Aero123421/tidal-kit/bindings/go/v2"
)

func main() {
	labels := []string{"開発", "検証", "本番"}
	term := tidal.TerminalOptions{ControllingTTY: !tidal.StandardTTY()}
	i, ok, err := tidal.PickCLI(labels, term)
	if err != nil {
		log.Fatal(err)
	}
	if ok {
		if _, err := fmt.Println(labels[i]); err != nil {
			log.Fatal(err)
		}
	}
}
