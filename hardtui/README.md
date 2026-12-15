# `hardtui`

Fai l'hardening in una normale shell bash e intanto vedi lo script che lo
riproduce. Binario statico: gira su Debian 12 e 13 senza installare niente
(`amd64` per i PC normali, `arm64` per VM su Mac Apple Silicon: `uname -m`).

```bash
scp bin/hardtui-amd64 studente@IP:hardtui    # dal tuo PC
./hardtui                                    # sulla macchina, PRIMA di iniziare
```

Al primo avvio salva lo stato della macchina: **le modifiche fatte prima non
finiscono nello script**. Lo script e' sempre aggiornato in `hardening.sh` (o
`-o FILE`). Per finire: `exit`. Se lo rilanci riprende da dove eri rimasto;
`--reset` riparte da zero.

| Tasto | Effetto |
|-------|---------|
| `Ctrl+T` | passa dalla shell allo script e viceversa (anche col click) |
| `Shift+PagSu/PagGiu`, rotella | scorre l'output della shell |
| Nello script: frecce, `PagSu/PagGiu`, `n`/`p`, `t` | scorre, sezione successiva/precedente, prossimo TODO |
| Nello script: `z`, `+`/`-`, `m`, `q` | pannello intero, larghezza, mouse libero per copiare, esci |

**Cattura:** pacchetti, utenti/gruppi/password/scadenze, file in `/etc`, `/root`,
`/home`, `/opt`, `/srv`, `/usr/local`, `/var/www` e crontab, permessi e SUID su
tutto il disco, capabilities, servizi, iptables.

**Non cattura** (da aggiungere con il comando `extra`, che apre i comandi da
accodare allo script): `chattr`, ACL, `sysctl -w` senza file in `/etc/sysctl.d`,
regole `nft` non salvate in `/etc/nftables.conf`, permessi cambiati sui file di un
pacchetto appena installato, container Docker. `fstab`, `hosts`, `hostname` e i
file oltre 1 MB sono segnalati come `# TODO`.

> Lo script va eseguito da root con `sudo` o `su -` (non `su` da solo: mancherebbe
> `/usr/sbin` nel `PATH`).
>
> Prima della consegna prova lo script su una macchina pulita.
> Per ricompilare: `./build.sh` (serve Go).

## Se la TUI non funziona

`hardsnap.sh` fa le stesse cose da una shell normale, senza binari. Usa lo stesso
snapshot: se la TUI si rompe a meta' puoi continuare da li' senza perdere niente.

```bash
scp ../hardsnap.sh studente@IP:        # la TUI ne lascia una copia in /root/.hardsnap/
bash hardsnap.sh start                 # PRIMA di iniziare (non serve se la TUI era gia' partita)
bash hardsnap.sh preview               # mostra lo script, "+" = righe nuove dall'ultima preview
bash hardsnap.sh preview -f            # in un secondo terminale: segue le modifiche dal vivo
bash hardsnap.sh extra                 # comandi da accodare allo script
bash hardsnap.sh build                 # ALLA FINE: crea hardening.sh (o: build FILE)
bash hardsnap.sh reset                 # riparte da zero
```

## File

| File | Descrizione |
|------|-------------|
| `bin/` | Binari pronti (`amd64`, `arm64`). |
| `../hardsnap.sh` | Il motore bash, usabile anche da solo come riserva della TUI. |
| `tui/`, `hardsnap.go` | Sorgenti Go dell'interfaccia. |
| `build.sh` | Ricompila i binari. |
