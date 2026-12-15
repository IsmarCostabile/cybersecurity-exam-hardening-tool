# =====================================================================
# Copiare file da/verso la macchina d'esame (Debian 12) via SSH - scp
# =====================================================================
# Scenario: sei collegato in SSH ad una macchina Debian e devi portarci
# sopra i tuoi script/cheat-sheet oppure scaricare file dalla macchina
# (log, config, backup) verso il tuo PC.
#
# CONVENZIONE usata qui sotto:
#   LOCALE  = il tuo PC (da cui lanci ssh)
#   REMOTO  = la macchina d'esame (utente@IP, es. studente@10.0.0.5)
#
# REGOLA D'ORO: scp NON si lancia DENTRO la sessione ssh, ma dal tuo PC.
# Il "verso" lo decidi dall'ordine degli argomenti: <sorgente> <destinazione>

------------------------------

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

------------------------------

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

------------------------------

# ATTENZIONE: scp NON preserva proprietario e permessi come l'originale
#
# I file copiati con scp risultano di proprieta' dell'utente con cui ti sei
# collegato, con permessi "di default". Se devi mantenere/ripristinare
# owner e permessi (es. ricollocare un file di config), sistema a mano sul remoto:
    chown root:root /etc/ssh/sshd_config      # l'owner root si imposta solo da root / con sudo
    chmod 600 /etc/ssh/sshd_config            # permessi corretti per un file sensibile

------------------------------

# Chiavi SSH - evitare di digitare la password ad ogni scp
#
# Durante l'esame velocizza molto se devi copiare file piu' volte.

# 1. Genera una coppia di chiavi sul tuo PC (se non ne hai gia' una)
    ssh-keygen -t ed25519 -C "esame"

# 2. Copia la chiave PUBBLICA sulla macchina d'esame
    ssh-copy-id studente@10.0.0.5
    # da questo momento ssh/scp non chiedono piu' la password

------------------------------

# Diagnostica rapida se scp non parte
#
# Verificare che la macchina sia raggiungibile e la porta SSH aperta:
    ping -c 3 10.0.0.5
    nc -zv 10.0.0.5 22            # -z: solo check, -v: verbose -> "succeeded!" = porta aperta

# Verificare che SSH stia ascoltando SUL SERVER (dentro la sessione ssh):
    ss -tlnp | grep :22

# Se scp fallisce ma ssh funziona, lancia con -v per vedere dove si blocca:
    scp -v ./file studente@10.0.0.5:/tmp/
