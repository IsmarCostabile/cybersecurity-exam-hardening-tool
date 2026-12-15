package main

import (
	"slices"
	"testing"
)

func TestSections(t *testing.T) {
	var p preview
	p.set("#!/bin/bash\n\ngroupadd a\nuseradd a\n\ncat > /etc/x <<'FINE_FILE'\nuno\n\ndue\nFINE_FILE\nchmod 644 /etc/x\n\n# TODO: y\n", 10, false)
	var got []int
	for i := range p.lines {
		if p.isSection(i) {
			got = append(got, i)
		}
	}
	if want := []int{2, 5, 12}; !slices.Equal(got, want) {
		t.Fatalf("sezioni %v, attese %v", got, want)
	}
}
