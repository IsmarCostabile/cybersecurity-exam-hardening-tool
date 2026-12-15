package main

import "testing"

func TestParser(t *testing.T) {
	var p parser
	var got string
	// la stessa sequenza spezzata in ogni punto deve dare gli stessi token
	in := "ab\x1b[A\x14\x1b[<64;10;5M\x1b[200~x\x14y\x1b[201~\x1b[[B\x1bf\r"
	want := ""
	for _, tk := range p.feed([]byte(in), false) {
		want += tk.raw
	}
	if want != in {
		t.Fatalf("persi dei byte: %q", want)
	}
	for i := 1; i < len(in); i++ {
		p, got = parser{}, ""
		ctrlT := 0
		for _, part := range []string{in[:i], in[i:]} {
			for _, tk := range p.feed([]byte(part), false) {
				got += tk.raw
				if tk.key == "ctrl-t" {
					ctrlT++
				}
			}
		}
		if got != in || ctrlT != 1 {
			t.Fatalf("taglio %d: %q ctrl-t=%d", i, got, ctrlT)
		}
	}
	if tk := (&parser{}).feed([]byte("\x1b"), true); len(tk) != 1 || tk[0].key != "esc" {
		t.Fatalf("Esc da solo: %+v", tk)
	}
}

func TestEncode(t *testing.T) {
	home := token{raw: "\x1b[1~", key: "home"} // console Linux
	if got := encode(home, true, false); got != "\x1bOH" {
		t.Fatalf("home: %q", got)
	}
	if got := encode(token{raw: "a\nb", paste: true}, false, false); got != "a\rb" {
		t.Fatalf("incolla: %q", got)
	}
}

func TestFit(t *testing.T) {
	for _, c := range []struct {
		in      string
		skip, w int
		want    string
	}{{"a\tb", 0, 10, "a       b "}, {"abcdef", 2, 3, "cde"}, {"\x1b[31mx", 0, 4, "?[31"}, {"è", 0, 2, "è "}} {
		if got := fit(c.in, c.skip, c.w); got != c.want {
			t.Errorf("fit(%q)=%q, atteso %q", c.in, got, c.want)
		}
	}
}
