package main

import (
	"bytes"
	"strconv"
	"strings"
)

// token e' un'unita' di input del terminale: un tasto, un evento del mouse o
// del testo incollato.
type token struct {
	raw   string // byte originali
	key   string // nome normalizzato per i tasti speciali ("up", "home", ...)
	paste bool
	mouse *mouseEvent
}

type mouseEvent struct {
	btn, x, y int // coordinate a partire da 1
	release   bool
}

const (
	pasteStart = "\x1b[200~"
	pasteEnd   = "\x1b[201~"
)

// keyNames riunisce le varianti dei vari terminali (xterm, console Linux, tmux).
var keyNames = map[string]string{
	"\x1b[A": "up", "\x1bOA": "up", "\x1b[B": "down", "\x1bOB": "down",
	"\x1b[C": "right", "\x1bOC": "right", "\x1b[D": "left", "\x1bOD": "left",
	"\x1b[H": "home", "\x1bOH": "home", "\x1b[1~": "home", "\x1b[7~": "home",
	"\x1b[F": "end", "\x1bOF": "end", "\x1b[4~": "end", "\x1b[8~": "end",
	"\x1b[5~": "pgup", "\x1b[6~": "pgdn",
	"\x1b[5;2~": "shift-pgup", "\x1b[6;2~": "shift-pgdn",
	"\x1b[[A": "f1", "\x1b[[B": "f2", "\x1b[[C": "f3", "\x1b[[D": "f4", "\x1b[[E": "f5",
	"\x1b": "esc", "\x14": "ctrl-t", "\r": "enter",
}

// parser spezza lo stream di stdin in token, anche se le sequenze arrivano a meta'.
type parser struct {
	buf     []byte
	inPaste bool
}

// feed aggiunge dati e restituisce i token completi. Con flush=true anche una
// sequenza incompleta viene consegnata (serve per il tasto Esc da solo).
func (p *parser) feed(data []byte, flush bool) []token {
	p.buf = append(p.buf, data...)
	var out []token
	for len(p.buf) > 0 {
		if p.inPaste {
			i := bytes.Index(p.buf, []byte(pasteEnd))
			if i < 0 {
				// l'ultimo pezzo potrebbe essere l'inizio del terminatore
				n := len(p.buf) - len(pasteEnd)
				if n > 0 {
					out = append(out, token{raw: string(p.buf[:n]), paste: true})
					p.buf = append([]byte(nil), p.buf[n:]...)
				}
				return out
			}
			if i > 0 {
				out = append(out, token{raw: string(p.buf[:i]), paste: true})
			}
			out = append(out, token{raw: pasteEnd, key: "paste-end"})
			p.buf = p.buf[i+len(pasteEnd):]
			p.inPaste = false
			continue
		}
		n := seqLen(p.buf)
		if n == 0 {
			if !flush {
				return out
			}
			n = len(p.buf)
		}
		raw := string(p.buf[:n])
		p.buf = p.buf[n:]
		t := token{raw: raw, key: keyNames[raw]}
		if raw == pasteStart {
			t.key = "paste-start"
			p.inPaste = true
		} else if strings.HasPrefix(raw, "\x1b[<") {
			t.mouse = parseMouse(raw)
		}
		out = append(out, t)
	}
	return out
}

func (p *parser) pending() bool { return len(p.buf) > 0 && !p.inPaste }

// seqLen restituisce la lunghezza del primo token, 0 se e' incompleto.
func seqLen(b []byte) int {
	if b[0] != 0x1b {
		if b[0] < 0x20 || b[0] == 0x7f {
			return 1
		}
		n := 1
		for n < len(b) && b[n] >= 0x20 && b[n] != 0x7f {
			n++
		}
		return n
	}
	if len(b) == 1 {
		return 0
	}
	switch b[1] {
	case 'O':
		if len(b) < 3 {
			return 0
		}
		return 3
	case '[':
		if len(b) >= 3 && b[2] == '[' { // F1-F5 della console Linux
			if len(b) < 4 {
				return 0
			}
			return 4
		}
		for i := 2; i < len(b); i++ {
			if b[i] >= 0x40 && b[i] <= 0x7e {
				return i + 1
			}
		}
		return 0
	case 0x1b:
		return 1
	}
	return 2 // Alt+tasto
}

func parseMouse(raw string) *mouseEvent {
	f := strings.Split(raw[3:len(raw)-1], ";")
	if len(f) != 3 {
		return nil
	}
	var v [3]int
	for i := range f {
		n, err := strconv.Atoi(f[i])
		if err != nil {
			return nil
		}
		v[i] = n
	}
	return &mouseEvent{btn: v[0], x: v[1], y: v[2], release: raw[len(raw)-1] == 'm'}
}

// encode traduce un token nei byte attesi da un programma con TERM=xterm-256color.
func encode(t token, appCursor, bracketed bool) string {
	arrow := func(c string) string {
		if appCursor {
			return "\x1bO" + c
		}
		return "\x1b[" + c
	}
	switch t.key {
	case "up":
		return arrow("A")
	case "down":
		return arrow("B")
	case "right":
		return arrow("C")
	case "left":
		return arrow("D")
	case "home":
		return arrow("H")
	case "end":
		return arrow("F")
	case "f1", "f2", "f3", "f4":
		return "\x1bO" + string("PQRS"[t.key[1]-'1'])
	case "f5":
		return "\x1b[15~"
	case "paste-start", "paste-end":
		if !bracketed {
			return ""
		}
	}
	if t.paste && !bracketed {
		return strings.ReplaceAll(t.raw, "\n", "\r")
	}
	return t.raw
}
