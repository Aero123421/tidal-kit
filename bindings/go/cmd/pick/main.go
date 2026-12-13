package main

import (
	"context"
	"fmt"
	"log"
	"os"
	"os/signal"
	"syscall"

	"github.com/Aero123421/tidal-kit/bindings/go/v2"
)

func main() {
	labels := []string{"開発", "検証", "本番"}
	term := tidal.TerminalOptions{ControllingTTY: !tidal.StandardTTY()}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM, syscall.SIGHUP)
	i, ok, err := tidal.PickContext(ctx, labels, term)
	stop()
	if err != nil {
		log.Fatal(err)
	}
	if ok {
		if _, err := fmt.Println(labels[i]); err != nil {
			log.Fatal(err)
		}
	}
}
