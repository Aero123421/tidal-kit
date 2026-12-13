package main

import (
	"fmt"
	"log"

	"github.com/Aero123421/tidal-kit/bindings/go/v2"
)

func main() {
	labels := []string{"開発", "検証", "本番"}
	i, ok, err := tidal.Pick(labels)
	if err != nil {
		log.Fatal(err)
	}
	if ok {
		fmt.Println(labels[i])
	}
}
