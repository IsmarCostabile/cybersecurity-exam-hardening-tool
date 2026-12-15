// hardtui: a sinistra una normale shell bash, a destra lo script di hardening
// che si aggiorna in tempo reale. Il lavoro vero lo fa hardsnap.sh, incluso nel
// binario: qui ci sono solo il terminale e l'interfaccia.
package main

import (
	"bufio"
	"bytes"
	"crypto/md5"
	"errors"
	"flag"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"

	"golang.org/x/term"

	"hardsnap"
)

const (
	stateDir = "/root/.hardsnap"
	engine   = stateDir + "/hardsnap.sh"
	rcFile   = stateDir + "/bashrc"
	genFile  = stateDir + "/generated" // percorsi e md5 degli script generati
)

// La shell resta quella di root; si aggiunge solo l'avviso "comando finito"
// (una sequenza invisibile intercettata dalla TUI) e il comando extra.
const rcText = `[ -f /etc/bash.bashrc ] && . /etc/bash.bashrc
[ -f ~/.bashrc ] && . ~/.bashrc
extra() { "${EDITOR:-$(command -v nano || command -v vim || echo vi)}" ` + stateDir + `/extra.sh; }
__hardtui() { printf '\033]7777;\007'; }
PROMPT_COMMAND="${PROMPT_COMMAND:+$PROMPT_COMMAND; }__hardtui"
`

func main() {
	if err := run(); err != nil {
		fmt.Fprintln(os.Stderr, "hardtui:", err)
		os.Exit(1)
	}
}

func run() error {
	out := flag.String("o", "hardening.sh", "file da generare")
	reset := flag.Bool("reset", false, "cancella lo snapshot e riparte dallo stato attuale")
	flag.Usage = func() {
		fmt.Fprintln(os.Stderr, "Uso: hardtui [-o FILE] [--reset]\n"+
			"Avvialo PRIMA di iniziare l'hardening: al primo avvio salva lo stato della macchina.")
		flag.PrintDefaults()
	}
	flag.Parse()

	self, err := os.Executable()
	if err != nil {
		return err
	}
	if os.Geteuid() != 0 {
		sudo, err := exec.LookPath("sudo")
		if err != nil {
			return errors.New("servono i permessi di root: entra con 'su -' e riprova")
		}
		return syscall.Exec(sudo, append([]string{"sudo", self}, os.Args[1:]...), os.Environ())
	}
	if os.Getenv("HARDTUI") != "" {
		return errors.New("e' gia' in esecuzione in questa shell")
	}
	if !term.IsTerminal(0) || !term.IsTerminal(1) {
		return errors.New("serve un terminale interattivo (con docker/ssh usa -it / -t)")
	}
	outPath, err := filepath.Abs(*out)
	if err != nil {
		return err
	}

	if *reset {
		fmt.Printf("Cancello lo snapshot in %s? Le modifiche gia' fatte non finiranno nello script [s/N] ", stateDir)
		ans, _ := bufio.NewReader(os.Stdin).ReadString('\n')
		if a := strings.ToLower(strings.TrimSpace(ans)); a != "s" && a != "si" {
			return errors.New("annullato")
		}
		gen, _ := os.ReadFile(genFile) // serve ancora per riconoscere i vecchi script
		if err := os.RemoveAll(stateDir); err != nil {
			return err
		}
		if err := os.MkdirAll(stateDir, 0o700); err != nil {
			return err
		}
		if err := os.WriteFile(genFile, gen, 0o600); err != nil {
			return err
		}
	}
	if err := os.MkdirAll(stateDir, 0o700); err != nil {
		return err
	}
	if err := os.WriteFile(engine, hardsnap.Script, 0o700); err != nil {
		return err
	}
	if err := os.WriteFile(rcFile, []byte(rcText), 0o600); err != nil {
		return err
	}
	os.Setenv("HARDSNAP_SKIP", self)
	os.Setenv("HARDSNAP_OUT", outPath)

	if _, err := os.Stat(stateDir + "/before"); err != nil {
		fmt.Println("Salvo lo stato iniziale della macchina...")
		cmd := exec.Command("bash", engine, "start")
		cmd.Stderr = os.Stderr
		if err := cmd.Run(); err != nil {
			return fmt.Errorf("snapshot non riuscito: %w", err)
		}
	}
	note, err := protect(outPath)
	if err != nil {
		return err
	}

	w, err := newUI(outPath, note)
	if err != nil {
		return err
	}
	uiErr := w.loop()
	w.restore()
	if uiErr != nil {
		return uiErr
	}

	fmt.Println("Genero la versione finale...")
	text, err := generate()
	if err != nil {
		return fmt.Errorf("%w\n(in %s resta l'ultima versione valida)", err, outPath)
	}
	if err := save(outPath, text); err != nil {
		return err
	}
	fmt.Printf("Creato %s: rileggilo prima di consegnarlo.\n", outPath)
	for i, l := range strings.Split(text, "\n") {
		if strings.HasPrefix(l, "# TODO") {
			fmt.Printf("  riga %d: %s\n", i+1, l)
		}
	}
	fmt.Println("Per riprendere da dove eri rimasto basta rilanciare hardtui.")
	return nil
}

// generate esegue il motore e restituisce lo script.
func generate() (string, error) {
	cmd := exec.Command("bash", engine, "build", "-")
	cmd.Dir = "/"
	// fuori dal terminale: un Ctrl+C non deve interrompere la generazione
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	var stdout, stderr bytes.Buffer
	cmd.Stdout, cmd.Stderr = &stdout, &stderr
	if err := cmd.Run(); err != nil {
		msg := strings.TrimSpace(stderr.String())
		if msg == "" {
			msg = err.Error()
		}
		return "", errors.New("generazione non riuscita: " + msg)
	}
	return stdout.String(), nil
}

// protect evita di sovrascrivere file altrui o correzioni fatte a mano.
func protect(path string) (note string, err error) {
	cur, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return "", nil
	} else if err != nil {
		return "", err
	}
	if last, err := os.ReadFile(stateDir + "/out"); err == nil && bytes.Equal(last, cur) {
		return "", nil
	}
	if !generated(path, cur) {
		return "", fmt.Errorf("%s esiste gia' e non e' stato creato da hardtui: scegli un altro nome con -o", path)
	}
	for i := 1; ; i++ {
		bak := fmt.Sprintf("%s.%d.bak", path, i)
		if _, err := os.Lstat(bak); err == nil {
			continue
		}
		return "versione precedente salvata in " + filepath.Base(bak), os.Rename(path, bak)
	}
}

// generated dice se il file e' uno script di hardtui, anche se corretto a mano.
func generated(path string, text []byte) bool {
	if p, err := filepath.EvalSymlinks(path); err == nil {
		path = p
	}
	sum := fmt.Sprintf("%x", md5.Sum(text))
	gen, _ := os.ReadFile(genFile)
	for _, l := range strings.Split(string(gen), "\n") {
		if l == path || l == sum {
			return true
		}
	}
	return false
}

// save scrive in modo atomico: il file su disco e' sempre uno script completo.
func save(path, text string) error {
	if cur, err := os.ReadFile(path); err == nil && string(cur) == text {
		return nil
	}
	tmp := stateDir + "/out.tmp"
	if err := os.WriteFile(tmp, []byte(text), 0o700); err != nil {
		return err
	}
	// con sudo il file va all'utente vero, che cosi' puo' scaricarlo via scp
	if uid, err := strconv.Atoi(os.Getenv("SUDO_UID")); err == nil {
		if gid, err := strconv.Atoi(os.Getenv("SUDO_GID")); err == nil {
			_ = os.Chown(tmp, uid, gid)
		}
	}
	if err := os.Rename(tmp, path); err == nil {
		return nil
	}
	// altro filesystem: copia diretta
	if err := os.WriteFile(path, []byte(text), 0o700); err != nil {
		return err
	}
	return os.Chmod(path, 0o700)
}
