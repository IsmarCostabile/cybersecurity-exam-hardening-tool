package main

import (
	"fmt"
	"hash/fnv"
	"io"
	"io/fs"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"time"
	"unicode/utf8"

	"charm.land/cvt"
	uv "github.com/charmbracelet/ultraviolet"
	"github.com/charmbracelet/x/ansi"
	"github.com/creack/pty"
	"golang.org/x/term"
)

type built struct {
	text string
	err  error
}

// ui e' tutta gestita da una sola goroutine (loop): le altre spediscono eventi.
type ui struct {
	out, note string
	snapDate  string
	old       *term.State

	w, h      int
	split     int // percentuale di larghezza della shell
	zoom      bool
	onScript  bool // il pannello attivo e' lo script
	confirm   bool
	mouse     bool
	altScreen bool
	modes     map[ansi.Mode]bool
	scroll    int // righe di scrollback della shell
	frame     []string

	emu     *cvt.Emulator
	partial []byte // carattere UTF-8 incompleto a fine lettura
	ptmx    *os.File
	cmd     *exec.Cmd
	keys    *queue

	script   preview
	building bool
	dirty    bool      // una modifica e' arrivata durante la generazione
	due      time.Time // prossima generazione programmata
	lastOK   time.Time
	buildErr string
	builtCh  chan built
}

// queue e' una coda illimitata verso la shell: incollare molto testo non deve
// bloccare l'interfaccia.
type queue struct {
	mu   sync.Mutex
	cond *sync.Cond
	buf  []byte
}

func newQueue() *queue { q := &queue{}; q.cond = sync.NewCond(&q.mu); return q }

func (q *queue) Write(p []byte) (int, error) {
	q.mu.Lock()
	q.buf = append(q.buf, p...)
	q.mu.Unlock()
	q.cond.Signal()
	return len(p), nil
}

func (q *queue) drain(w io.Writer) {
	for {
		q.mu.Lock()
		for len(q.buf) == 0 {
			q.cond.Wait()
		}
		b := q.buf
		q.buf = nil
		q.mu.Unlock()
		if _, err := w.Write(b); err != nil {
			return
		}
	}
}

func newUI(out, note string) (*ui, error) {
	u := &ui{out: out, note: note, split: 50, mouse: true,
		modes: map[ansi.Mode]bool{}, keys: newQueue(), builtCh: make(chan built, 1)}
	if d, err := os.ReadFile(stateDir + "/before/date"); err == nil {
		u.snapDate = strings.TrimSpace(string(d))
	}
	var err error
	if u.w, u.h, err = term.GetSize(1); err != nil {
		return nil, err
	}
	sw, _ := u.widths()
	u.emu = cvt.NewEmulator(sw, u.bodyH())
	u.emu.SetCallbacks(cvt.Callbacks{
		AltScreen:   func(on bool) { u.altScreen = on; u.scroll = 0 },
		EnableMode:  func(m ansi.Mode) { u.modes[m] = true },
		DisableMode: func(m ansi.Mode) { u.modes[m] = false },
		Bell:        func() { os.Stdout.WriteString("\a") },
	})
	u.emu.RegisterOscHandler(7777, func([]byte) bool { u.refresh(0); return true })

	u.cmd = exec.Command("bash", "--rcfile", rcFile, "-i")
	u.cmd.Env = shellEnv()
	u.ptmx, err = pty.StartWithSize(u.cmd, &pty.Winsize{Cols: uint16(sw), Rows: uint16(u.bodyH())})
	if err != nil {
		return nil, fmt.Errorf("shell non avviata: %w", err)
	}
	go u.keys.drain(u.ptmx)
	go func() { _, _ = io.Copy(u.keys, u.emu) }() // risposte del terminale ai programmi

	if u.old, err = term.MakeRaw(0); err != nil {
		return nil, err
	}
	os.Stdout.WriteString("\x1b[?1049h\x1b[2J\x1b[?2004h")
	u.setMouse(true)
	return u, nil
}

func shellEnv() []string {
	skip := map[string]bool{"TERM": true, "HOME": true, "USER": true, "LOGNAME": true, "SHELL": true,
		"PATH": true, "HARDTUI": true, "HARDSNAP_SKIP": true, "HARDSNAP_OUT": true, "COLUMNS": true, "LINES": true,
		"COLORTERM": true, "TMUX": true, "STY": true}
	var env []string
	for _, e := range os.Environ() {
		if k, _, _ := strings.Cut(e, "="); !skip[k] {
			env = append(env, e)
		}
	}
	// 'su' senza '-' su Debian lascia fuori le cartelle sbin
	path := os.Getenv("PATH")
	for _, d := range []string{"/usr/local/sbin", "/usr/sbin", "/sbin"} {
		if !strings.Contains(":"+path+":", ":"+d+":") {
			path = d + ":" + path
		}
	}
	// senza locale vim e nano rovinano le lettere accentate
	if os.Getenv("LANG") == "" && os.Getenv("LC_ALL") == "" && os.Getenv("LC_CTYPE") == "" {
		env = append(env, "LANG=C.UTF-8")
	}
	return append(env, "TERM=xterm-256color", "HOME=/root", "USER=root", "LOGNAME=root",
		"SHELL=/bin/bash", "PATH="+path, "HARDTUI=1")
}

func (u *ui) setMouse(on bool) {
	u.mouse = on
	if on {
		os.Stdout.WriteString("\x1b[?1000h\x1b[?1002h\x1b[?1006h")
	} else {
		os.Stdout.WriteString("\x1b[?1006l\x1b[?1002l\x1b[?1000l")
	}
}

func (u *ui) restore() {
	if u.old == nil {
		return
	}
	u.setMouse(false)
	os.Stdout.WriteString("\x1b[?2004l\x1b[0m\x1b[?25h\x1b[?1049l")
	_ = term.Restore(0, u.old)
	u.old = nil
}

func (u *ui) bodyH() int { return max(2, u.h-2) }

// widths restituisce la larghezza di shell e script (0 = pannello nascosto).
func (u *ui) widths() (int, int) {
	if u.zoom || u.w < 40 {
		if u.onScript {
			return 0, u.w
		}
		return max(2, u.w), 0
	}
	l := (u.w - 1) * u.split / 100
	return l, u.w - 1 - l
}

func (u *ui) resize() {
	if w, h, err := term.GetSize(1); err == nil {
		u.w, u.h = w, h
	}
	u.frame = nil
	os.Stdout.WriteString("\x1b[0m\x1b[2J")
	sw, _ := u.widths()
	if sw > 0 { // se e' nascosta la shell tiene la sua dimensione
		u.emu.Resize(sw, u.bodyH())
		_ = pty.Setsize(u.ptmx, &pty.Winsize{Cols: uint16(sw), Rows: uint16(u.bodyH())})
	}
	u.script.clamp(u.bodyH())
}

// refresh programma una generazione fra d (quella piu' vicina vince).
func (u *ui) refresh(d time.Duration) {
	if t := time.Now().Add(d); u.due.IsZero() || t.Before(u.due) {
		u.due = t
	}
}

func (u *ui) startBuild() {
	if u.due.IsZero() || time.Now().Before(u.due) {
		return
	}
	u.due = time.Time{}
	if u.building {
		u.dirty = true
		return
	}
	u.building = true
	go func() {
		text, err := generate()
		u.builtCh <- built{text, err}
	}()
}

func (u *ui) finishBuild(b built) {
	u.building = false
	if u.dirty {
		u.dirty = false
		u.refresh(0)
	}
	if b.err != nil {
		u.buildErr = strings.ReplaceAll(b.err.Error(), "\n", " ")
		return
	}
	u.script.set(b.text, u.bodyH(), !u.onScript)
	if err := save(u.out, b.text); err != nil {
		u.buildErr = err.Error()
		return
	}
	u.buildErr = ""
	u.lastOK = time.Now()
}

// fingerprint cambia quando cambia qualcosa nelle cartelle di configurazione:
// cosi' lo script si aggiorna anche mentre un editor e' aperto.
func fingerprint() uint64 {
	h := fnv.New64a()
	for _, root := range []string{"/etc", "/var/spool/cron", "/usr/local", stateDir + "/extra.sh"} {
		_ = filepath.WalkDir(root, func(p string, d fs.DirEntry, err error) error {
			if err != nil {
				return nil
			}
			if i, err := d.Info(); err == nil {
				if st, ok := i.Sys().(*syscall.Stat_t); ok {
					fmt.Fprint(h, p, st.Ctim.Sec, st.Ctim.Nsec, st.Size)
				}
			}
			return nil
		})
	}
	return h.Sum64()
}

func (u *ui) loop() error {
	input := make(chan []byte)
	go func() {
		for {
			b := make([]byte, 4096)
			n, err := os.Stdin.Read(b)
			if err != nil {
				close(input)
				return
			}
			input <- b[:n]
		}
	}()
	output := make(chan []byte, 16)
	go func() {
		for {
			b := make([]byte, 32768)
			n, err := u.ptmx.Read(b)
			if n > 0 {
				output <- b[:n]
			}
			if err != nil {
				return
			}
		}
	}()
	exited := make(chan struct{})
	go func() { _ = u.cmd.Wait(); close(exited) }()
	changes := make(chan struct{}, 1)
	go func() {
		last := fingerprint()
		for range time.Tick(time.Second) {
			if f := fingerprint(); f != last {
				last = f
				select {
				case changes <- struct{}{}:
				default:
				}
			}
		}
	}()
	winch := make(chan os.Signal, 1)
	signal.Notify(winch, syscall.SIGWINCH)
	quit := make(chan os.Signal, 1)
	signal.Notify(quit, syscall.SIGTERM, syscall.SIGHUP, syscall.SIGINT)

	var ps parser
	var esc <-chan time.Time
	tick := time.NewTicker(200 * time.Millisecond)
	u.refresh(0)
	u.draw()
	for {
		select {
		case b, ok := <-input:
			if !ok {
				u.kill()
				return nil
			}
			for _, t := range ps.feed(b, false) {
				if u.handle(t) {
					return nil
				}
			}
			esc = nil
			if ps.pending() {
				esc = time.After(40 * time.Millisecond)
			}
		case <-esc:
			esc = nil
			for _, t := range ps.feed(nil, true) {
				if u.handle(t) {
					return nil
				}
			}
		case b := <-output:
			u.feed(b)
			// si accorpa l'output gia' pronto per non ridisegnare troppo
			for more := true; more; {
				select {
				case b := <-output:
					u.feed(b)
				default:
					more = false
				}
			}
		case <-exited:
			u.finish()
			return nil
		case <-quit:
			u.kill()
			u.finish()
			return nil
		case <-winch:
			u.resize()
		case <-changes:
			u.refresh(300 * time.Millisecond)
		case b := <-u.builtCh:
			u.finishBuild(b)
		case <-tick.C:
		}
		u.startBuild()
		u.draw()
	}
}

// feed passa l'output all'emulatore sostituendo i byte che non sono UTF-8 valido
// (es. cat di un binario): altrimenti si mangerebbero la sequenza successiva.
func (u *ui) feed(b []byte) {
	b = append(u.partial, b...)
	u.partial = nil
	clean := make([]byte, 0, len(b)+8)
	for len(b) > 0 {
		r, n := utf8.DecodeRune(b)
		if r == utf8.RuneError && n == 1 {
			if !utf8.FullRune(b) { // carattere spezzato fra due letture
				u.partial = append([]byte(nil), b...)
				break
			}
			clean = append(clean, "\uFFFD"...)
		} else {
			clean = append(clean, b[:n]...)
		}
		b = b[n:]
	}
	_, _ = u.emu.Write(clean)
}

func (u *ui) kill() {
	if u.cmd.Process != nil {
		_ = u.cmd.Process.Signal(syscall.SIGHUP)
	}
}

// finish aspetta un'eventuale generazione in corso: non devono girarne due insieme.
func (u *ui) finish() {
	if u.building {
		<-u.builtCh
		u.building = false
	}
}

// handle gestisce un token; restituisce true se bisogna uscire.
func (u *ui) handle(t token) bool {
	if t.mouse != nil {
		u.handleMouse(*t.mouse)
		return false
	}
	if u.confirm {
		u.confirm = false
		if t.raw == "s" || t.raw == "S" || t.raw == "y" {
			u.kill()
			u.finish()
			return true
		}
		return false
	}
	if t.key == "ctrl-t" {
		u.focus(!u.onScript)
		return false
	}
	if u.onScript {
		u.scriptKey(t)
		return false
	}
	switch t.key {
	case "shift-pgup":
		u.scrollShell(u.bodyH() / 2)
		return false
	case "shift-pgdn":
		u.scrollShell(-u.bodyH() / 2)
		return false
	case "enter":
		// se il comando apre un'altra shell (su, sudo -i) il prompt non avvisa
		u.refresh(1500 * time.Millisecond)
	}
	u.scroll = 0
	_, _ = io.WriteString(u.keys, encode(t, u.modes[ansi.ModeCursorKeys], u.modes[ansi.ModeBracketedPaste]))
	return false
}

func (u *ui) focus(script bool) {
	if u.onScript == script {
		return
	}
	u.onScript = script
	if u.zoom || u.w < 40 {
		u.resize()
	}
}

func (u *ui) scrollShell(n int) {
	if !u.altScreen {
		u.scroll = max(0, min(u.scroll+n, u.emu.ScrollbackLen()))
	}
}

func (u *ui) scriptKey(t token) {
	h := u.bodyH()
	p := &u.script
	key := t.key
	if key == "" {
		key = t.raw
	}
	switch key {
	case "esc":
		u.focus(false)
	case "up", "k":
		p.top--
	case "down", "j", "enter":
		p.top++
	case "pgup", "shift-pgup", "b":
		p.top -= h - 1
	case "pgdn", "shift-pgdn", " ":
		p.top += h - 1
	case "home", "g":
		p.top, p.left = 0, 0
	case "end", "G":
		p.top = len(p.lines)
	case "right", "l":
		p.left += 8
	case "left", "h":
		p.left -= 8
	case "n":
		p.jump(1, h, p.isSection)
	case "p":
		p.jump(-1, h, p.isSection)
	case "t":
		old := p.top
		p.jump(1, h, p.isTodo)
		if p.top == old { // ricomincia dall'inizio
			p.top = -1
			p.jump(1, h, p.isTodo)
		}
	case "r":
		u.refresh(0)
	case "z":
		u.zoom = !u.zoom
		u.resize()
	case "+", "-":
		d := 5
		if key == "+" {
			d = -5
		}
		u.split = max(20, min(80, u.split+d))
		u.resize()
	case "m":
		u.setMouse(!u.mouse)
	case "q":
		u.confirm = true
	}
	p.clamp(h)
}

func (u *ui) mouseMode() bool {
	return u.modes[ansi.ModeMouseX10] || u.modes[ansi.ModeMouseNormal] ||
		u.modes[ansi.ModeMouseButtonEvent] || u.modes[ansi.ModeMouseAnyEvent]
}

func (u *ui) handleMouse(m mouseEvent) {
	sw, pw := u.widths()
	x, y := m.x-1, m.y-2
	onShell := sw > 0 && (pw == 0 || x < sw)
	wheel := m.btn&64 != 0
	up := m.btn&1 == 0
	if !wheel && !m.release && m.btn&32 == 0 && y >= 0 && y < u.bodyH() {
		u.focus(!onShell)
	}
	if !onShell {
		if wheel {
			d := 3
			if up {
				d = -3
			}
			u.script.top += d
			u.script.clamp(u.bodyH())
		}
		return
	}
	if y < 0 || y >= u.bodyH() || x >= sw {
		return
	}
	switch {
	case u.mouseMode():
		b := m.btn
		if u.modes[ansi.ModeMouseExtSgr] {
			_, _ = io.WriteString(u.keys, ansi.MouseSgr(byte(b), x, y, m.release))
		} else {
			if m.release {
				b = 3
			}
			_, _ = io.WriteString(u.keys, ansi.MouseX10(byte(b), x, y))
		}
	case wheel && u.altScreen:
		k := token{key: "down"}
		if up {
			k.key = "up"
		}
		_, _ = io.WriteString(u.keys, strings.Repeat(encode(k, u.modes[ansi.ModeCursorKeys], false), 3))
	case wheel && up:
		u.scrollShell(3)
	case wheel:
		u.scrollShell(-3)
	}
}

// ---------------------------------------------------------------- disegno

func (u *ui) draw() {
	sw, pw := u.widths()
	rows := make([]string, 0, u.h)

	bar := func(text string, w int, active bool) string {
		c := "\x1b[0;7m"
		if active {
			c = "\x1b[0;1;30;42m"
		}
		return c + fit(" "+text, 0, w) + sgrReset
	}
	head := ""
	if sw > 0 {
		t := "SHELL (root)"
		if u.scroll > 0 {
			t += fmt.Sprintf("  [-%d righe]", u.scroll)
		}
		head += bar(t, sw, !u.onScript)
	}
	if sw > 0 && pw > 0 {
		head += "│"
	}
	if pw > 0 {
		t := fmt.Sprintf("%s  %d righe", filepath.Base(u.out), len(u.script.lines))
		if u.script.todos > 0 {
			t += fmt.Sprintf("  %d TODO", u.script.todos)
		}
		if n := len(u.script.lines) - u.bodyH(); n > 0 {
			t += fmt.Sprintf("  %d%%", u.script.top*100/n)
		}
		if u.building {
			t += "  aggiorno..."
		}
		head += bar(t, pw, u.onScript)
	}
	rows = append(rows, head)

	for y := 0; y < u.bodyH(); y++ {
		r := ""
		if sw > 0 {
			r = u.shellRow(y, sw)
		}
		if sw > 0 && pw > 0 {
			r += sgrDim + "│" + sgrReset
		}
		if pw > 0 {
			r += u.script.row(y, pw)
		}
		rows = append(rows, r)
	}
	rows = append(rows, u.status())

	var b strings.Builder
	b.WriteString("\x1b[?25l")
	for i, r := range rows {
		if i < len(u.frame) && u.frame[i] == r {
			continue
		}
		fmt.Fprintf(&b, "\x1b[%d;1H%s", i+1, r)
	}
	changed := b.Len() > len("\x1b[?25l")
	u.frame = rows
	cur := "\x1b[?25l"
	if !u.onScript && u.scroll == 0 && !u.emu.CursorHidden() {
		p := u.emu.CursorPosition()
		cur = fmt.Sprintf("\x1b[%d;%dH\x1b[?25h", p.Y+2, min(p.X, sw-1)+1)
	}
	if !changed {
		b.Reset()
	}
	b.WriteString(cur)
	os.Stdout.WriteString(b.String())
}

func (u *ui) shellRow(y, w int) string {
	var b strings.Builder
	b.WriteString(sgrReset)
	sb := u.emu.ScrollbackLen()
	var prev uv.Style
	for x := 0; x < w; {
		var c *uv.Cell
		if y < u.scroll {
			c = u.emu.ScrollbackCellAt(x, sb-u.scroll+y)
		} else {
			c = u.emu.CellAt(x, y-u.scroll)
		}
		content, n := " ", 1
		var st uv.Style
		if c != nil {
			st = c.Style
			if c.Content != "" && c.Width > 0 && x+c.Width <= w {
				content, n = c.Content, c.Width
			}
		}
		b.WriteString(uv.StyleDiff(&prev, &st))
		b.WriteString(content)
		prev = st
		x += n
	}
	b.WriteString(sgrReset)
	return b.String()
}

func (u *ui) status() string {
	color, text := "\x1b[0;37;44m", ""
	switch {
	case u.confirm:
		color, text = "\x1b[0;1;30;43m", "Chiudere la shell e salvare lo script? [s/N]"
	case u.buildErr != "":
		color, text = "\x1b[0;1;37;41m", u.buildErr
	case u.onScript:
		text = "Ctrl+T/Esc shell | frecce PgUp PgDn scorri | n/p sezione | t TODO | z zoom | +/- larghezza | r aggiorna | m mouse | q esci"
		if !u.mouse {
			text = "[mouse libero: seleziona e copia] " + text
		}
	default:
		text = "Ctrl+T script | exit per finire | extra = aggiungi comandi a mano"
		if !u.lastOK.IsZero() {
			text += " | salvato " + u.lastOK.Format("15:04:05")
		}
		if u.snapDate != "" {
			text += " | snapshot " + u.snapDate
		}
		if u.note != "" {
			text += " | " + u.note
		}
	}
	return color + fit(" "+text, 0, u.w) + sgrReset
}
