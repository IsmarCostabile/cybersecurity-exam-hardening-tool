# =====================================================================
# Hardening di sistema (Debian 12) - SSH, servizi/porte, utenti
# =====================================================================
# Comandi utili per mettere in sicurezza una macchina Debian a cui si e'
# collegati via SSH. Vedi anche comandi_utili.sh per sudo/iptables/PAM/GRUB.

------------------------------
# ============================  HARDENING SSH  ========================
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
# gia' una chiave funzionante (ssh-copy-id), altrimenti ti chiudi fuori!

# Verificare che la configurazione sia valida PRIMA di riavviare:
    sshd -t          # nessun output = sintassi ok

# Applicare le modifiche (su Debian 12 il servizio si chiama 'ssh', non 'sshd'):
    systemctl reload ssh
    # tieni aperta una seconda sessione SSH mentre testi, per non restare chiuso fuori

# Se hai cambiato porta, ricordati di aprirla sul firewall (vedi iptables in comandi_utili.sh)
# e di connetterti con:  ssh -p 2222 studente@IP

------------------------------
# ======================  SERVIZI E PORTE APERTE  =====================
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
# =========================  UTENTI E AUDIT  ==========================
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
