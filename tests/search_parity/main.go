package main

import (
	"fmt"
	"os"
	"strings"

	ui "github.com/Aero123421/tidal-kit/bindings/go/v2"
)

func check(err error) {
	if err != nil {
		panic(err)
	}
}

func load(path string) []string {
	data, err := os.ReadFile(path)
	check(err)
	return strings.Split(string(data), "\x1e")
}

func main() {
	labels := load("labels")
	var index ui.FilterIndex
	check(index.Append(labels...))
	var hits []uint32
	for _, q := range load("queries") {
		var err error
		hits, err = index.Filter(q, hits)
		if len(q) > 512 {
			_, _, _, findErr := ui.Find("", q)
			if err != ui.ErrRange || findErr != ui.ErrRange {
				panic("accepted 513 bytes")
			}
			fmt.Println("limit")
			continue
		}
		check(err)
		first := []uint32{99}
		n, err := index.FilterInto(q, first)
		check(err)
		if n != len(hits) || n > 0 && first[0] != hits[0] {
			panic("bad bounded results")
		}
		for start, before := 0, 0; start <= len(labels); start++ {
			for before < len(hits) && hits[before] < uint32(start) {
				before++
			}
			suffix, err := index.FilterFrom(q, start, nil)
			check(err)
			if len(suffix) != len(hits)-before {
				panic("wrong suffix length")
			}
			for j, id := range suffix {
				if id != hits[before+j] {
					panic("wrong suffix IDs")
				}
			}
		}
		for _, row := range hits {
			start, end, ok, err := ui.Find(labels[row], q)
			check(err)
			if !ok {
				panic("missing span")
			}
			fmt.Printf("%d:%d:%d ", row, start, end)
		}
		fmt.Println()
	}
}
