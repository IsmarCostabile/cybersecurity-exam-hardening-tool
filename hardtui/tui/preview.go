package main

import (
	"strings"
	"time"

	"github.com/charmbracelet/x/ansi"
)

const (
	sgrReset  = "\x1b[0m"
	sgrPath   = "\x1b[1;34m"
	sgrDim    = "\x1b[90m"
	sgrTodo   = "\x1b[1;33m"
	sgrNew    = "\x1b[32m"
	newMarker = "\x1b[1;32m+\x1b[0m"
)

// preview e' il pannello destro: lo script generato, con le righe nuove evidenziate.
type preview struct {
	lines   []string
	heredoc []bool // la riga e' contenuto di un file
	fresh   map[int]bool
	freshAt time.Time
	top     int
	left    int
	todos   int
}

// set sostituisce il contenuto; se follow e' true scorre fino alla prima novita'.
func (p *preview) set(text string, height int, follow bool) (changed bool) {
	lines := strings.Split(strings.TrimRight(text, "\n"), "\n")
	old := map[string]int{}
	for _, l := range p.lines {
		old[l]++
	}
	first := len(p.lines) == 0
	same := len(lines) == len(p.lines)
	if same {
		for i := range lines {
			if lines[i] != p.lines[i] {
				same = false
				break
			}
		}
	}
	if same {
		return false
	}
	p.fresh = map[int]bool{}
	firstNew := -1
	for i, l := range lines {
		if old[l] > 0 {
			old[l]--
		} else if !first {
			p.fresh[i] = true
			if firstNew < 0 && l != "" {
				firstNew = i
			}
		}
	}
	p.freshAt = time.Now()
	p.lines = lines
	p.heredoc = make([]bool, len(lines))
	p.todos = 0
	end := ""
	for i, l := range lines {
		if end != "" {
			p.heredoc[i] = true
			if l == end {
				end = ""
			}
			continue
		}
		if j := strings.Index(l, "<<'FINE_"); j >= 0 {
			end = strings.TrimSuffix(l[j+3:], "'")
		}
		if strings.HasPrefix(l, "# TODO") {
			p.todos++
		}
	}
	if follow && firstNew >= 0 {
		if firstNew < p.top || firstNew >= p.top+height {
			p.top = firstNew - height/4
		}
	}
	p.clamp(height)
	return true
}

func (p *preview) clamp(height int) {
	p.top = max(0, min(p.top, len(p.lines)-height))
	p.left = max(0, p.left)
}

// jump porta in cima la prossima riga (dir=+1/-1) che soddisfa match.
func (p *preview) jump(dir, height int, match func(i int) bool) {
	for i := p.top + dir; i >= 0 && i < len(p.lines); i += dir {
		if match(i) {
			p.top = i
			p.clamp(height)
			return
		}
	}
}

// isSection: le sezioni sono i blocchi separati da una riga vuota.
func (p *preview) isSection(i int) bool {
	return i > 0 && p.lines[i] != "" && !p.heredoc[i] && p.lines[i-1] == "" && !p.heredoc[i-1]
}

func (p *preview) isTodo(i int) bool {
	return !p.heredoc[i] && strings.HasPrefix(p.lines[i], "# TODO")
}

// row disegna la riga di schermo y, larga esattamente w colonne.
func (p *preview) row(y, w int) string {
	i := p.top + y
	if i >= len(p.lines) {
		return strings.Repeat(" ", w)
	}
	l := p.lines[i]
	style := ""
	switch {
	case p.heredoc[i]:
		style = sgrDim
		if strings.HasPrefix(l, "FINE_") {
			break
		}
		if s := strings.TrimSpace(l); s != "" && s[0] != '#' {
			style = "" // nei file di configurazione contano le righe attive
		}
	case strings.HasPrefix(l, "# TODO"):
		style = sgrTodo
	case strings.Contains(l, "<<'FINE_"):
		style = sgrPath
	case strings.HasPrefix(l, "#"):
		style = sgrDim
	}
	mark := " "
	if p.fresh[i] {
		mark = newMarker
		if time.Since(p.freshAt) < 4*time.Second {
			style = sgrNew
		}
	}
	return mark + style + fit(l, p.left, w-1) + sgrReset
}

// fit espande i tab, salta le prime skip colonne e riempie fino a w.
func fit(s string, skip, w int) string {
	var b strings.Builder
	col, used := 0, 0
	put := func(str string, n int) bool {
		if col >= skip {
			if used+n > w {
				return false
			}
			b.WriteString(str)
			used += n
		}
		col += n
		return true
	}
	for _, r := range s {
		ok := true
		switch {
		case r == '\t':
			for n := 8 - col%8; n > 0 && ok; n-- {
				ok = put(" ", 1)
			}
		case r < 0x20 || (r >= 0x7f && r < 0xa0):
			ok = put("?", 1)
		default:
			ok = put(string(r), ansi.StringWidth(string(r)))
		}
		if !ok {
			break
		}
	}
	if used < w {
		b.WriteString(strings.Repeat(" ", w-used))
	}
	return b.String()
}
