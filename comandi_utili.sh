# Configura sudo affinche' un utente possa eseguire un solo comando specifico con esso
# es. sudo nmap

# Creare un file di configurazione dedicato nella directory /etc/sudoers.d/
#
# Trovare il path assoluto dell'eseguibile (es. command --search powertop -> /usr/bin/powertop)
#
# Crea un file dedicato sotto /etc/sudoers.d/NUOVO_FILE
#
# all'interno scrivere: 

    NOME_UTENTE ALL=(root) /usr/bin/powertop

# Per permettere solo un comando con argomenti specifici basta scrivere il comando con i suoi argomenti nel file, esempio con nginx:

    NOME_UTENTE ALL=(root) /usr/bin/systemctl restart nginx

# NOTA: Si possono anche scrivere espressioni regolari nel sudoers file

# Per eseguire il comando ma impedendo l'esecuzione con qualsiasi tipo di argomento va specificato l'argomento vuoto con la stringa vuota "":

    NOME_UTENTE ALL=(root) /usr/bin/reboot ""

------------------------------

# Cercare tutti gli eseguibili con SUID e SGID
# Trovare eseguibili che permettono di eseguirli con privilegio di un altro utente
# attraverso SUID e SGID (Set User ID e Set Group ID)
# SUID -> quando e' attivo permette di eseguire un file con i permessi di chi lo ha creato
# es. passwd ha il bit SUID attivo ed e' di proprieta' di root -> un utente normale lo puo' usare per modificare la sua password in /etc/shadow

    find -type f -executable -perm -4000 -ls -xdev 2>/dev/null
    # N.B. 4000 e' per SUID e 2000 per SGID, si puo' adoperare 6000 mettendoli in or con /6000

# Spiegazione parametri individuali: 
# /: da dove in poi cercare quindi mettiamo da root
# type -f: solo file regolari (esclude cartelle, symlink e file di dispositivo)
# -executable: Inlcude solo i file che hanno il permesso di esecuzione
# -perm: permission (-4000 SUID, -2000 SGID, /6000)
# -ls: mostra i permessi completi per ogni file
# -xdev: blocca la ricerca al solo filesystem di partenza evitando partizioni o file-system virtuali
# 2>/dev/null: re-indirizziamo lo stderr a null per evitare messaggi di permesso vietato etc.

------------------------------

ollama run qwen4 abliterated TODO

Creare uno unit file di Systemd per permettere una shell aperta a tutti sulla rete (netcat in modalità listen con il processo /bin/bash) e provare a connettersi dalla propria macchina usando netcat

------------------------------

# Installare e configurare un modulo PAM per richiedere caratteristiche minime alla password
#
# modulo: libpam-pwquality
#
    sudo apt update && sudo apt install libpam-pwquality
#
# verifica che il modulo sia stato registrato automaticamente nella configurazione PAM eseguendo:
    grep pwquality /etc/pam.d/common-password
# dovrebbe uscire: 'password requisite pam_pwquality.so retry=3'

# Configura i requisiti
    sudo vim /etc/security/pwquality.conf
# opzioni da aggiunger/decommentare: 
# minlen = 8
# ucredit = -1 (sta per upper-case ed il numero indica almeno 1 carattere richiesto)
# lcredit = -1 (lower-case)
# ocredit = -1 (carattere speciale)
# dcredit = -1 (numero)
# enforce_for_root (significa che anche root viene bloccato quando imposta passwd per altri utenti)

------------------------------

# Imposta una password a GRUB così da non permettere l'avvio del sistema operativo con parametri del kernel non standard
#
# Va creato uno superuser grub
#
# 1. genera hash della password
    sudo grub-mkpasswd-pbkdf2
# copia tutta la stringa che inizia con grub.pbkdf2.sha512.1000....
# definisci utente e password in GRUB 
# modifica /etc/grub.d/40_custom aggiungendo in fondo:
    set superusers="admin"
    password_pbkdf2 admin grub.pbkdf2.sha512.10000.XXXXXXXX...

# Per evitare che altri utenti leggano il file
    sudo chmod 700 /etc/grub.d/40_custom

# A questo punto qualsiasi avvio richiederebbe la password, per permettere il boot standard:
    sudo cp /etc/grub.d/10_linux /root/10_linux.bak
    sudo sed -i 's/^CLASS="--class gnu-linux --class gnu --class os"/CLASS="--class gnu-linux --class gnu --class os --unrestricted"/' /etc/grub.d/10_linux

# rigenera la configurazione con
    sudo update-grub

------------------------------


