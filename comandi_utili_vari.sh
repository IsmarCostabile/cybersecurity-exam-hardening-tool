# =====================================================================
# Comandi utili vari (Debian 12) - SSH, copia file, hardening di sistema
# =====================================================================
# Scenario: sei collegato in SSH ad una macchina Debian, devi portarci sopra
# i tuoi script/cheat-sheet (o scaricare log, config, backup) e metterla in
# sicurezza.
#
# INDICE
#   1. Connessione e chiavi SSH     (dal tuo PC)
#   2. Trasferimento file con scp   (dal tuo PC)
#   3. Hardening SSH                (sulla macchina d'esame)
#   4. Servizi e porte aperte       (sulla macchina d'esame)
#   5. Utenti e audit               (sulla macchina d'esame)
#
# CONVENZIONE usata qui sotto:
#   LOCALE  = il tuo PC (da cui lanci ssh)
#   REMOTO  = la macchina d'esame (utente@IP, es. studente@10.0.0.5)
#
# I comandi delle sezioni 3-5 richiedono quasi tutti root (su - oppure sudo).
# Per sudo/iptables/PAM/GRUB vedi esercizi_preparativi_consigliati.sh

------------------------------
# ==================  1. CONNESSIONE E CHIAVI SSH  ==================
------------------------------

# Chiavi SSH - evitare di digitare la password ad ogni scp
#
# Durante l'esame velocizza molto se devi copiare file piu' volte, ed e' il
# prerequisito per impostare 'PasswordAuthentication no' (vedi sezione 3).

# 1. Genera una coppia di chiavi sul tuo PC (se non ne hai gia' una)
    ssh-keygen -t ed25519 -C "esame"

# 2. Copia la chiave PUBBLICA sulla macchina d'esame
    ssh-copy-id studente@10.0.0.5
    # da questo momento ssh/scp non chiedono piu' la password

# Diagnostica rapida se ssh/scp non parte
#
# Verificare che la macchina sia raggiungibile e la porta SSH aperta:
    ping -c 3 10.0.0.5
    nc -zv 10.0.0.5 22            # -z: solo check, -v: verbose -> "succeeded!" = porta aperta

# Verificare che SSH stia ascoltando SUL SERVER (dentro la sessione ssh):
    ss -tlnp | grep :22

# Se scp fallisce ma ssh funziona, lancia con -v per vedere dove si blocca:
    scp -v ./file studente@10.0.0.5:/tmp/

------------------------------
# ==================  2. TRASFERIMENTO FILE (SCP)  ==================
------------------------------

# REGOLA D'ORO: scp NON si lancia DENTRO la sessione ssh, ma dal tuo PC.
# Il "verso" lo decidi dall'ordine degli argomenti: <sorgente> <destinazione>

# scp - copia di file/cartelle su SSH
#
# Copiare un file DAL LOCALE AL REMOTO (upload)
    scp ./shell.php studente@10.0.0.5:/tmp/
    # sintassi: scp SORGENTE_LOCALE utente@IP:PERCORSO_REMOTO

# Copiare un file DAL REMOTO AL LOCALE (download)
    scp studente@10.0.0.5:/etc/ssh/sshd_config ./sshd_config.bak
    # sintassi: scp utente@IP:PERCORSO_REMOTO DESTINAZIONE_LOCALE

# Copiare un'intera cartella (ricorsivo)
    scp -r ./miei_script studente@10.0.0.5:/home/studente/

# Se SSH e' su una porta diversa dalla 22, la porta per scp si indica con -P (maiuscola!)
    scp -P 2222 ./shell.php studente@10.0.0.5:/tmp/
    # ATTENZIONE: in ssh la porta e' -p minuscola, in scp e' -P MAIUSCOLA

# Spiegazione parametri:
# -r : ricorsivo, per copiare cartelle
# -P : porta SSH (default 22)
# -p : (minuscola) preserva permessi/timestamp del file
# -C : comprime i dati durante il trasferimento (utile su rete lenta)
# -i CHIAVE : usa una chiave privata specifica (es. -i ~/.ssh/id_ed25519)
# -v : verbose, utile per capire perche' una connessione fallisce

# Verificare l'INTEGRITA' di un file trasferito (che sia arrivato intatto)
#
# Dopo una copia (specie se interrotta e ripresa) conviene controllare che la
# versione remota e quella locale siano identiche: si confronta l'hash.

# Calcola l'hash sui DUE lati e confronta a occhio che sia uguale:
    sha256sum ./file                                   # in locale
    ssh studente@10.0.0.5 "sha256sum /tmp/file"        # sul remoto

# Oppure confronto automatico in un solo comando (nessun output = identici):
    diff <(sha256sum < ./file) <(ssh studente@10.0.0.5 "sha256sum < /tmp/file")
    # N.B. 'sha256sum < file' NON stampa il nome file, cosi' gli hash sono confrontabili direttamente

# ATTENZIONE: scp NON preserva proprietario e permessi come l'originale
#
# I file copiati con scp risultano di proprieta' dell'utente con cui ti sei
# collegato, con permessi "di default". Se devi mantenere/ripristinare
# owner e permessi (es. ricollocare un file di config), sistema a mano sul remoto:
    chown root:root /etc/ssh/sshd_config      # l'owner root si imposta solo da root / con sudo
    chmod 600 /etc/ssh/sshd_config            # permessi corretti per un file sensibile

------------------------------
# ========================  3. HARDENING SSH  =======================
------------------------------

# Configurazione del server SSH: /etc/ssh/sshd_config
#
# Modificare il file (meglio fare prima un backup) e impostare le direttive:
    cp /etc/ssh/sshd_config /etc/ssh/sshd_config.bak
    vim /etc/ssh/sshd_config

# Direttive utili all'esame (decommentare / impostare):
#   PermitRootLogin no          -> vieta il login diretto come root (ci si logga da utente + su/sudo)
#   PasswordAuthentication no   -> consente solo login con chiave (richiede chiave gia' caricata!)
#   PubkeyAuthentication yes    -> abilita l'autenticazione a chiave pubblica
#   PermitEmptyPasswords no     -> vieta account con password vuota
#   X11Forwarding no            -> disabilita il forwarding grafico se non serve
#   MaxAuthTries 3              -> limita i tentativi di autenticazione per connessione
#   AllowUsers studente admin   -> SOLO questi utenti possono loggarsi via SSH (whitelist)
#   Port 2222                   -> cambia la porta (riduce il rumore degli scan automatici)

# ATTENZIONE: prima di mettere 'PasswordAuthentication no' assicurati di avere
# gia' una chiave funzionante (ssh-copy-id, vedi sezione 1), altrimenti ti chiudi fuori!

# Verificare che la configurazione sia valida PRIMA di riavviare:
    sshd -t          # nessun output = sintassi ok

# Applicare le modifiche (su Debian 12 il servizio si chiama 'ssh', non 'sshd'):
    systemctl reload ssh
    # tieni aperta una seconda sessione SSH mentre testi, per non restare chiuso fuori

# Se hai cambiato porta, ricordati di aprirla sul firewall (vedi iptables in
# esercizi_preparativi_consigliati.sh) e di connetterti con:
    ssh -p 2222 studente@10.0.0.5
    scp -P 2222 ./file studente@10.0.0.5:/tmp/     # in scp la porta e' -P MAIUSCOLA

------------------------------
# ===================  4. SERVIZI E PORTE APERTE  ===================
------------------------------

# Principio: meno servizi girano, meno superficie d'attacco. Enumerare e
# spegnere cio' che non serve.

# Elencare le porte/servizi IN ASCOLTO (chi espone cosa sulla rete)
    ss -tlnp
    # -t: TCP, -l: solo in ascolto (listening), -n: numerico (no DNS), -p: mostra il processo
    # per UDP usare -u al posto (o insieme) a -t:  ss -ulnp

# Elencare tutti i servizi systemd attivi
    systemctl list-units --type=service --state=running

# Vedere i servizi abilitati all'avvio (partono al boot)
    systemctl list-unit-files --type=service --state=enabled

# Fermare e disabilitare un servizio inutile (es. un web server non richiesto)
    systemctl disable --now NOME_SERVIZIO
    # disable: non parte piu' al boot | --now: lo ferma anche subito

# Mascherare un servizio: impedisce del tutto che venga avviato (anche da dipendenze)
    systemctl mask NOME_SERVIZIO
    # per riabilitarlo in futuro:  systemctl unmask NOME_SERVIZIO

# Scoprire quale pacchetto/processo apre una certa porta (es. la 80)
    ss -tlnp | grep :80
    lsof -i :80            # in alternativa, mostra il processo che usa la porta

------------------------------
# =======================  5. UTENTI E AUDIT  =======================
------------------------------

# Verificare account con UID 0 (sono root a tutti gli effetti: dovrebbe esserci SOLO root)
    awk -F: '($3 == 0) {print $1}' /etc/passwd
    # output atteso: solo "root". Qualsiasi altro nome qui e' una backdoor!

# Elencare gli utenti con una shell di login valida (possono loggarsi)
    grep -vE '/(nologin|false)$' /etc/passwd
    # gli account di servizio dovrebbero avere /usr/sbin/nologin o /bin/false

# Disabilitare la shell di login ad un account di servizio (non deve poter loggarsi)
    usermod -s /usr/sbin/nologin NOME_UTENTE

# Cercare account SENZA password (campo password vuoto in /etc/shadow -> pericolosissimo)
    awk -F: '($2 == "") {print $1}' /etc/shadow

# Bloccare / sbloccare un account
    passwd -l NOME_UTENTE        # -l: lock (blocca il login con password)
    passwd -u NOME_UTENTE        # -u: unlock
    passwd -S NOME_UTENTE        # -S: stato dell'account (L=locked, P=password ok, NP=no password)

# Chi puo' usare sudo (membri del gruppo sudo) - verificare non ci siano utenti non previsti
    getent group sudo

# Controllare gli ultimi login e i tentativi falliti (audit degli accessi)
    last                 # login andati a buon fine (da /var/log/wtmp)
    lastb                # tentativi di login FALLITI (da /var/log/btmp, serve root)
    lastlog              # ultimo accesso per OGNI utente

# Verificare le regole sudo attive per un utente (cosa puo' eseguire con sudo)
    sudo -l -U NOME_UTENTE
