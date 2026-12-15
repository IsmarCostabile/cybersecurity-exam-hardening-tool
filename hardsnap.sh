#!/bin/bash
# hardsnap.sh - genera uno script bash dalle modifiche fatte a un server Debian
#
#   ./hardsnap.sh start            PRIMA di iniziare: salva lo stato
#   ./hardsnap.sh preview          mostra lo script; "+" = righe nuove dall'ultima volta
#   ./hardsnap.sh preview -f       in un secondo terminale: segue le modifiche dal vivo
#   ./hardsnap.sh extra            comandi da accodare allo script
#   ./hardsnap.sh build [FILE]     ALLA FINE: genera hardening.sh ("-" = stdout)
#   ./hardsnap.sh reset            butta lo snapshot e riparte dallo stato attuale
#
# E' anche il motore della TUI (hardtui/), che lo include nel binario: lo snapshot
# e' lo stesso, quindi se la TUI si rompe si continua da qui senza perdere niente.
#
# Cattura: pacchetti, utenti/gruppi/password/scadenze, contenuto dei file in
#          $ROOTS, permessi e proprietari di tutto il disco (incl. SUID),
#          capabilities, servizi, regole iptables.
set -u
export LC_ALL=C PATH="$PATH:/usr/local/sbin:/usr/sbin:/sbin"

S=/root/.hardsnap
B=$S/before
A=$S/after
GEN=$S/generated        # percorsi e md5 degli script generati, da non includere
SELF=$(readlink -f "$0")
# Cartelle di cui si segue il CONTENUTO dei file (i permessi valgono ovunque)
ROOTS=(/etc /root /home /opt /srv /usr/local /usr/share/keyrings /var/www /var/spool/cron)
ROOTS_RE='^/(etc|root|home|opt|srv|usr/local|usr/share/keyrings|var/www|var/spool/cron)/'
MAX_NEW=300     # oltre questo numero di file nuovi fuori da /etc: solo un TODO

if [ "$(id -u)" -ne 0 ]; then
    command -v sudo > /dev/null && exec sudo bash "$SELF" "$@"
    echo "Servono i permessi di root: entra con 'su -' e riprova" >&2; exit 1
fi

# Percorsi da ignorare: specifici della macchina, generati, o pericolosi
skip() {
    case "$1" in
        /etc/passwd|/etc/passwd-|/etc/shadow|/etc/shadow-|/etc/group|/etc/group-|/etc/gshadow|/etc/gshadow-) return 0 ;;
        /etc/subuid|/etc/subuid-|/etc/subgid|/etc/subgid-|/etc/.pwd.lock|/etc/.updated) return 0 ;;
        /etc/fstab|/etc/mtab|/etc/hostname|/etc/hosts|/etc/resolv.conf|/etc/machine-id) return 0 ;;
        /etc/network/interfaces|/etc/adjtime|/etc/ld.so.cache) return 0 ;;
        /etc/ssh/ssh_host_*|/etc/ssl/certs/ca-certificates.crt|/etc/ssl/*/ssl-cert-snakeoil.*) return 0 ;;
        /etc/alternatives/*|/etc/rc?.d/*) return 0 ;;
        /etc/systemd/system/*.wants/*|/etc/systemd/system/*.requires/*) return 0 ;;
        "$S"|"$S"/*|"$SELF"|"${HARDSNAP_SKIP:-$SELF}"|*/hardtui|*/hardtui-a??64) return 0 ;;
        */.git/*|*/__pycache__/*|*/.cache/*|*/.local/share/*|*/.local/state/*|*/.config/htop/*) return 0 ;;
        */.bash_history|*/.python_history|*/.viminfo|*/.lesshst|*/.wget-hsts|*/.selected_editor) return 0 ;;
        */.sudo_as_admin_successful|*/.ssh/known_hosts|*/.ssh/known_hosts.old) return 0 ;;
    esac
    grep -qxF -- "$1" "$GEN"
}
# Come skip, ma solo per i file NUOVI: backup e residui degli editor
skip_new() {
    case "$1" in *.swp|*.swo|*.swx|*~|*.bak|*.save|*.dpkg-*|*.ucf-*) return 0 ;; esac
    skip "$1"
}

# ---------------------------------------------------------------- snapshot

ipt() {     # stampa le regole senza commenti e con i contatori azzerati
    command -v "$1" > /dev/null &&
        "$1" 2>/dev/null | sed -e '/^#/d' -e 's/^\(:.*\) \[[0-9]*:[0-9]*\]$/\1 [0:0]/'
}

state() {   # $1 = directory in cui salvare lo stato
    dpkg-query -W -f='${db:Status-Status}\t${Package}\t${Version}\n' |
        sed -n 's/^installed\t//p' | sort -u > "$1/vers"
    cut -f1 "$1/vers" | sort -u > "$1/pkgs"
    apt-mark showmanual | sed 's/:.*//' | sort -u > "$1/manual"

    # file che appartengono ai pacchetti (lento: si rifa' solo se dpkg e' cambiato)
    if ! [ "$S/cache.owned" -nt /var/lib/dpkg/status ]; then
        dpkg-query -W -f='${db:Status-Status} ${binary:Package}\n' | sed -n 's/^installed //p' |
            xargs dpkg-query -L 2>/dev/null | sed -E 's#^/(bin|sbin|lib)/#/usr/\1/#' | sort -u > "$S/cache.owned"
    fi
    cp "$S/cache.owned" "$1/owned"

    systemctl list-unit-files --type=service,socket,timer --no-legend --no-pager 2>/dev/null |
        awk '{print $1, $2, $3}' | sort > "$1/units"

    # permessi di file e cartelle su tutti i dischi locali
    local mnt
    mapfile -t mnt < <({ echo /; awk '$3 ~ /^(ext[234]|xfs|btrfs|zfs|f2fs)$/ && $2 !~ /^\/(etc|var\/lib|run)\// {print $2}' /proc/mounts; } | sort -u)
    find "${mnt[@]}" -xdev \( -path /proc -o -path /sys -o -path /dev -o -path /run -o -path '/tmp/*' \
        -o -path '/var/tmp/*' -o -path '/var/lib/*' -o -path '/var/cache/*' \
        -o -path '/var/log/journal/*' -o -path "$S" \) -prune \
        -o \( -type f -o -type d \) -printf '%p\t%y\t%m\t%u\t%g\n' 2>/dev/null | sort -u > "$1/perms"

    # contenuto dei file seguiti (quelli oltre 1 MB solo per dimensione e data)
    find "${ROOTS[@]}" -xdev -path "$S" -prune -o -type f -size -1025k -exec md5sum {} + 2>/dev/null | sort -k2 > "$1/sums"
    find "${ROOTS[@]}" -xdev -path "$S" -prune -o -type f -size +1024k -printf '%p\t%s %T@\n' 2>/dev/null | sort > "$1/big"
    find "${ROOTS[@]}" -xdev -path "$S" -prune -o -type l -printf '%p\t%l\n' 2>/dev/null | sort > "$1/links"

    if command -v getcap > /dev/null; then
        getcap -r /usr /opt /srv /home /root 2>/dev/null | sort > "$1/caps"
    fi
    ipt iptables-save  > "$1/ipt4"
    ipt ip6tables-save > "$1/ipt6"
}

start() {
    [ -e "$B" ] && { echo "Snapshot del $(cat "$B/date") gia' presente: puoi continuare (per rifarlo: bash $0 reset)" >&2; exit 1; }
    # cartella provvisoria: uno snapshot interrotto a meta' non deve sembrare valido
    rm -rf "$S/tmp"; mkdir -p "$S/tmp" || exit 1
    chmod 700 "$S"
    cp -a /etc "$S/tmp/etc" || exit 1
    state "$S/tmp"
    date '+%d/%m %H:%M' > "$S/tmp/date"
    mv "$S/tmp" "$B" || exit 1
    echo "Snapshot salvato in $S. Ora puoi fare l'hardening."
}

# ------------------------------------------------------- sezioni dello script

sq() { printf "'%s'" "${1//\'/\'\\\'\'}"; }     # quoting con apici singoli
section() {         # stampa l'output del comando, se c'e', separato da una riga vuota
    local out
    out=$("$@")
    [ -n "$out" ] && printf '\n%s\n' "${out#$'\n'}"
}

# true se $1 compare negli script di un pacchetto installato dopo lo snapshot
from_pkg() {
    local p x f=()
    while read -r p; do
        for x in /var/lib/dpkg/info/"$p".postinst /var/lib/dpkg/info/"$p":*.postinst /usr/lib/sysusers.d/"$p".conf; do
            [ -f "$x" ] && f+=("$x")
        done
    done < <(comm -13 "$B/pkgs" "$A/pkgs")
    [ ${#f[@]} -gt 0 ] && grep -qwF -- "$1" "${f[@]}"
}

# Calcola una volta sola quali file emettere -> $A/emit
changed_files() {
    local f
    {
        dpkg-query -W -f='${Conffiles}\n' | awk 'NF>=2 {print $2 "  " $1}'
        cat /var/lib/ucf/hashfile 2>/dev/null
    } > "$A/conffiles"
    # Nuovo = non c'era prima e non e' semplicemente arrivato con un pacchetto
    awk '
        k=="c" {conf[$0]; next}
        k=="o" {own[$0]; next}
        k=="g" {gen[$0]; next}
        {p=substr($0,35); m=substr($0,1,32)}
        k=="b" {old[p]=m; if (p ~ "^/etc/skel/") skel[substr(p,11) m]; next}
        (m in gen) {next}
        (p in old) {if (old[p] != m) print "M" p; next}
        ($0 in conf) {next}
        p !~ "^/etc/" && (p in own) {next}
        p ~ "^/home/[^/]+/" {r=p; sub("^/home/[^/]+/","",r); if ((r m) in skel) next}
        {print "N" p}
    ' k=c "$A/conffiles" k=o "$A/owned" k=g "$GEN" <(md5sum < "$SELF" | cut -c1-32) k=b "$B/sums" k=a "$A/sums" |
    while IFS= read -r f; do
        case "$f" in
            N*) skip_new "${f#N}" && continue ;;
            M*) skip "${f#M}" && continue ;;
        esac
        f=${f#?}
        [ -f "$f" ] || continue
        printf '%s\n' "$f"
    done > "$A/emit"

    comm -13 "$B/big" "$A/big" | cut -f1 | while IFS= read -r f; do
        skip_new "$f" || grep -qxF -- "$f" "$A/owned" || printf '%s\n' "$f"
    done > "$A/todo_big"

    # Un albero enorme (git clone, pip install...) non ha senso dentro lo script
    : > "$A/todo_many"
    if [ "$(grep -cv '^/etc/' "$A/emit")" -gt $MAX_NEW ]; then
        grep -v '^/etc/' "$A/emit" | cut -d/ -f1-4 | sort | uniq -c > "$A/todo_many"
        grep '^/etc/' "$A/emit" > "$A/emit2"
        mv "$A/emit2" "$A/emit"
    fi
}

emit_files() {      # legge i percorsi da stdin
    local f o
    while IFS= read -r f; do
        o=$(find "$f" -maxdepth 0 -printf '%m %u:%g' 2>/dev/null)
        [ -n "$o" ] || continue
        echo
        if [ ! -s "$f" ]; then
            printf ': > %q\n' "$f"
        elif grep -qI . "$f" && ! grep -qx FINE_FILE "$f"; then
            printf "cat > %q <<'FINE_FILE'\n" "$f"
            cat "$f"
            [ -n "$(tail -c1 "$f")" ] && echo
            echo 'FINE_FILE'
        else
            printf "base64 -d > %q <<'FINE_FILE'\n" "$f"
            base64 "$f"
            echo 'FINE_FILE'
        fi
        printf 'chown %s %q\nchmod %s %q\n' "${o#* }" "$f" "${o%% *}" "$f"
    done
}

new_dirs() {        # cartelle nuove dentro $ROOTS
    local f m u g
    awk -F'\t' -v re="$ROOTS_RE" '
        k=="o" {own[$0]; next}
        k=="b" {old[$1]; next}
        $2=="d" && $1 ~ re && !($1 in old) && !($1 in own)' \
        k=o "$A/owned" k=b "$B/perms" k=a "$A/perms" |
    while IFS=$'\t' read -r f _ m u g; do
        skip "$f/x" && continue
        # cartelle nascoste nelle home: solo se contengono qualcosa di utile
        case "$f" in */.*) grep -qF -- "$f/" "$A/emit" || continue ;; esac
        [ -s "$A/todo_many" ] && [[ $f != /etc/* ]] && continue
        printf 'install -d -m %s -o %s -g %s %q\n' "$m" "$u" "$g" "$f"
    done
}

links() {
    local f t
    awk -F'\t' '
        k=="o" {own[$0]; next}
        k=="b" {old[$0]; next}
        !($0 in old) && !($1 in own)' \
        k=o "$A/owned" k=b "$B/links" k=a "$A/links" |
    while IFS=$'\t' read -r f t; do
        skip "$f" && continue
        case "$f" in
            /etc/ssl/certs/*) continue ;;
            /etc/systemd/system/default.target) ;;
            /etc/systemd/system/*) continue ;;      # li gestisce systemctl
        esac
        printf 'ln -sfn %q %q\n' "$t" "$f"
    done
}

removed() {         # file e cartelle cancellati
    local t f
    comm -23 "$B/owned" "$A/owned" > "$A/gone_pkg"      # spariti con il loro pacchetto
    {
        cut -f1 "$A/perms" "$A/links" "$A/big"
        cut -c35- "$A/sums"
    } > "$A/now"
    {
        # fuori da $ROOTS interessano solo i comandi e i binari SUID/SGID
        awk -F'\t' -v re="$ROOTS_RE" '
            k=="o" {own[$0]; next}
            $1 ~ re || (!($1 in own) && ($1 ~ "^/usr/s?bin/" || (length($3)==4 && $3 >= 2000))) {print $2 "\t" $1}' \
            k=o "$B/owned" k=b "$B/perms"
        cut -f1 "$B/links" "$B/big" | sed 's/^/f\t/'
        cut -c35- "$B/sums" | sed 's/^/f\t/'
    } | sort -u -t$'\t' -k2,2 > "$A/was"
    awk -F'\t' '
        k=="n" {now[$0]; next}
        k=="p" {gone[$0]; pkg[$0]; next}
        !($2 in now) {gone[$2]; l[++n]=$0}
        END {for (i=1; i<=n; i++) {
            split(l[i], x, "\t"); d=x[2]; sub("/[^/]*$", "", d)
            # se manca tutta la cartella basta cancellare quella
            if (!(d in gone) && !(x[2] in pkg)) print l[i]
        }}' k=n "$A/now" k=p "$A/gone_pkg" k=x "$A/was" |
    while IFS=$'\t' read -r t f; do
        skip "$f" && continue
        if [ -e "$f" ] || [ -L "$f" ]; then continue; fi
        # i link di systemd (alias, mask) li gestisce systemctl
        case "$f" in /etc/systemd/system/*) grep -qF -- "$f"$'\t' "$B/links" && continue ;; esac
        if [ "$t" = d ]; then printf 'rm -rf %q\n' "$f"; else printf 'rm -f %q\n' "$f"; fi
    done
}

perms() {           # permessi cambiati su file che esistevano gia'
    local t f m o
    awk -F'\t' '
        k=="e" {emit[$0]; next}
        k=="b" {m[$1]=$3; o[$1]=$4 ":" $5; next}
        !($1 in m) || ($1 in emit) {next}
        o[$1] != $4 ":" $5 {print "o\t" $1 "\t" $3 "\t" $4 ":" $5; next}
        m[$1] != $3 {print "m\t" $1 "\t" $3 "\t-"}' \
        k=e "$A/emit" k=b "$B/perms" k=a "$A/perms" |
    while IFS=$'\t' read -r t f m o; do
        case "$f" in "$SELF"|"${HARDSNAP_SKIP:-$SELF}"|*/.bash_history|*/.viminfo|*/.lesshst) continue ;; esac
        grep -qxF -- "$f" "$GEN" && continue
        # chown azzera SUID/SGID, quindi chmod va sempre dopo
        [ "$t" = o ] && printf 'chown %s %q\n' "$o" "$f"
        printf 'chmod %s %q\n' "$m" "$f"
    done
}

caps() {            # capabilities (setcap)
    local l f
    [ -f "$B/caps" ] && [ -f "$A/caps" ] || return
    comm -13 "$B/caps" "$A/caps" | while IFS= read -r l; do
        f=${l% *}
        grep -qxF -- "$f" "$A/owned" && ! grep -qxF -- "$f" "$B/owned" && continue
        printf 'setcap %s %q\n' "$(sq "${l##* }")" "$f"
    done
    comm -23 "$B/caps" "$A/caps" | while IFS= read -r l; do
        f=${l% *}
        grep -qF -- "$f " "$A/caps" || [ ! -f "$f" ] || printf 'setcap -r %q\n' "$f"
    done
}

members() { awk -F: '{n=split($4,a,","); for(i=1;i<=n;i++) if(a[i]!="") print $1, a[i]}' "$1" | sort; }

users() {
    local b=$B/etc n uid gid gecos home sh g l h last min max warn inact exp c
    local ouid ogid ogecos ohome osh oh olast omin omax owarn oinact oexp dmin dmax dwarn
    local -A ogr=() oline=() oshadow=() ngid=()

    # --- utenti e gruppi rimossi: per primi, perche' liberano UID e GID ---
    while IFS= read -r l; do oline[${l%%:*}]=$l; done < "$b/passwd"
    for n in "${!oline[@]}"; do
        grep -q "^$n:" /etc/passwd && continue
        IFS=: read -r _ _ uid _ _ home _ <<< "${oline[$n]}"
        c=
        # -f: userdel rifiuta gli UID 0 perche' "in uso" da init
        # -r: solo se anche la home e' davvero sparita
        if [ "$uid" -eq 0 ]; then c=" -f"
        elif [ ! -e "$home" ] && grep -qF -- "$home"$'\td\t' "$B/perms"; then c=" -r"
        fi
        echo "id -u $n > /dev/null 2>&1 && userdel$c $n"
    done | sort
    while IFS=: read -r n _; do
        grep -q "^$n:" /etc/group || echo "getent group $n > /dev/null && groupdel $n"
    done < "$b/group"

    # --- gruppi nuovi ---
    while IFS=: read -r n _; do ogr[$n]=1; done < "$b/group"
    while IFS=: read -r n _ gid _; do
        ngid[$gid]=${ngid[$gid]:-$n}
        [ -n "${ogr[$n]:-}" ] && continue
        if [ "$gid" -ge 1000 ] && [ "$gid" -ne 65534 ]; then
            echo "groupadd -g $gid $n"
        elif ! from_pkg "$n"; then
            echo "getent group $n > /dev/null || groupadd -r $n"
        fi
    done < /etc/group

    # --- utenti nuovi o modificati ---
    while IFS=: read -r n _ uid gid gecos home sh; do
        g=${ngid[$gid]:-$gid}
        if [ -z "${oline[$n]:-}" ]; then
            c="-g $g -d $(sq "$home")"
            [ -n "$gecos" ] && c="$c -c $(sq "$gecos")"
            [ -n "$sh" ] && c="$c -s $sh"
            if [ -d "$home" ] && [ "$uid" -ge 1000 ]; then c="$c -m"; else c="$c -M"; fi
            if [ "$uid" -eq 0 ]; then
                echo "useradd -o -u 0 $c $n"
            elif [ "$uid" -ge 1000 ] && [ "$uid" -ne 65534 ]; then
                echo "useradd -u $uid $c $n"
            elif ! from_pkg "$n"; then
                echo "id -u $n > /dev/null 2>&1 || useradd -r $c $n"
            fi
        else
            IFS=: read -r _ _ ouid ogid ogecos ohome osh <<< "${oline[$n]}"
            c=
            [ "$sh" != "$osh" ] && c="$c -s $(sq "$sh")"
            [ "$home" != "$ohome" ] && c="$c -d $(sq "$home")"
            [ "$gecos" != "$ogecos" ] && c="$c -c $(sq "$gecos")"
            [ "$gid" != "$ogid" ] && c="$c -g $g"
            [ "$uid" != "$ouid" ] && c="$c -u $uid"
            [ -n "$c" ] && echo "usermod$c $n"
        fi
    done < /etc/passwd

    # --- appartenenza ai gruppi ---
    comm -13 <(members "$b/group") <(members /etc/group) | while read -r g n; do
        echo "usermod -aG $g $n"
    done
    comm -23 <(members "$b/group") <(members /etc/group) | while read -r g n; do
        grep -q "^$n:" /etc/passwd && grep -q "^$g:" /etc/group && echo "gpasswd -d $n $g"
    done

    # --- password e scadenze ---
    dmin=$(awk '$1=="PASS_MIN_DAYS"{print $2}' "$b/login.defs" 2>/dev/null)
    dmax=$(awk '$1=="PASS_MAX_DAYS"{print $2}' "$b/login.defs" 2>/dev/null)
    dwarn=$(awk '$1=="PASS_WARN_AGE"{print $2}' "$b/login.defs" 2>/dev/null)
    while IFS= read -r l; do oshadow[${l%%:*}]=$l; done < "$b/shadow"
    while IFS=: read -r n h last min max warn inact exp _; do
        l=${oshadow[$n]:-}
        if [ -n "$l" ]; then
            IFS=: read -r _ oh olast omin omax owarn oinact oexp _ <<< "$l"
            if [ "$h" = "$oh" ]; then :
            elif [ "$h" = "!$oh" ] && [ -n "$oh" ]; then echo "usermod -L $n"
            elif [ "!$h" = "$oh" ] && [ -n "$h" ]; then echo "usermod -U $n"
            else echo "usermod -p $(sq "$h") $n"
            fi
        else
            uid=$(id -u "$n" 2>/dev/null) || continue
            from_pkg "$n" && continue
            [[ $h =~ ^[!*]+$ ]] || echo "usermod -p $(sq "$h") $n"
            [ "$uid" -ge 1000 ] || continue
            oh='' olast='' omin=$dmin omax=$dmax owarn=$dwarn oinact='' oexp=''
        fi
        c=
        if [ "$last" = 0 ]; then
            [ "$olast" != 0 ] && c="$c -d 0"
        # se la password e' nuova la data giusta e' quella in cui gira lo script
        elif [ -n "$l" ] && [ "$h" = "$oh" ] && [ "$last" != "$olast" ]; then
            c="$c -d ${last:--1}"
        fi
        [ "$min" != "$omin" ] && c="$c -m ${min:--1}"
        [ "$max" != "$omax" ] && c="$c -M ${max:--1}"
        [ "$warn" != "$owarn" ] && c="$c -W ${warn:--1}"
        [ "$inact" != "$oinact" ] && c="$c -I ${inact:--1}"
        [ "$exp" != "$oexp" ] && c="$c -E ${exp:--1}"
        [ -n "$c" ] && echo "chage$c $n"
    done < /etc/shadow
}

services() {
    local u st pr old
    [ -d /run/systemd/system ] || return
    awk 'NR==FNR {s[$1]=$2; next} s[$1] != $2 {print $1, $2, ($3==""?"-":$3), s[$1]}' \
        <(echo; cat "$B/units") "$A/units" |
    while read -r u st pr old; do
        if [ -z "$old" ]; then
            # unita' nuova: se viene da un pacchetto parte gia' con il suo preset
            if [ -f "/etc/systemd/system/$u" ]; then
                [ "$st" = disabled ] && continue
            else
                [ "$st" = "$pr" ] && continue
            fi
        fi
        [ "$old" = masked ] && echo "systemctl unmask $u"
        case "$st" in
            enabled)  echo "systemctl enable --now $u" ;;
            disabled) [ "$old" = masked ] || echo "systemctl disable --now $u" ;;
            masked)   echo "systemctl mask --now $u" ;;
        esac
    done
}

# Tiene solo le tabelle con qualcosa dentro, piu' quelle elencate in $2
ipt_norm() {
    awk -v force=" $2 " '
        /^\*/ {t=""; keep=index(force, " " substr($0,2) " ")}
        {t=t $0 "\n"}
        /^-/ || (/^:/ && $2!="ACCEPT") {keep=1}
        /^COMMIT/ && keep {printf "%s", t}' "$1"
}

firewall() {        # $1 = 4|6
    local b a tabs cmd=iptables
    [ "$1" = 6 ] && cmd=ip6tables
    b=$(ipt_norm "$B/ipt$1" "")
    tabs=$(sed -n 's/^\*//p' <<< "$b" | tr '\n' ' ')
    a=$(ipt_norm "$A/ipt$1" "$tabs")
    [ "$a" = "$b" ] && return
    printf "\n%s-restore <<'FINE_IPT'\n%s\nFINE_IPT\n" "$cmd" "$a"
    if [ -x /usr/sbin/netfilter-persistent ]; then
        echo 'netfilter-persistent save'
    else
        echo "# TODO: le regole IPv$1 si perdono al riavvio: installa iptables-persistent"
    fi
    grep -q DOCKER <<< "$a" &&
        echo "# TODO: ci sono regole create da Docker: controlla gli IP dei container"
}

apply() {
    grep -qE '^/etc/sysctl\.(conf|d/)' "$A/emit" && echo 'sysctl --system > /dev/null'
    if command -v update-grub > /dev/null; then
        if ! diff -q /etc/default/grub "$B/etc/default/grub" > /dev/null 2>&1 ||
           ! diff -rq /etc/grub.d "$B/etc/grub.d" > /dev/null 2>&1; then
            echo 'update-grub'
        fi
    fi
    grep -q '^/etc/ssh/sshd' "$A/emit" && echo 'sshd -t && systemctl restart ssh'
}

todo() {
    local f n
    for f in fstab hosts hostname network/interfaces; do
        cmp -s "/etc/$f" "$B/etc/$f" 2>/dev/null || [ ! -e "/etc/$f" ] || {
            echo "# TODO: /etc/$f e' cambiato, controlla e aggiungi la modifica a mano:"
            diff "$B/etc/$f" "/etc/$f" 2>&1 | sed -n 's/^\([<>]\)/#    \1/p'
        }
    done
    while IFS= read -r f; do
        echo "# TODO: $f supera 1 MB e non e' incluso, va copiato a parte"
    done < "$A/todo_big"
    while read -r n f; do
        echo "# TODO: $n file nuovi in $f non inclusi, vanno copiati a parte"
    done < "$A/todo_many"
}

build() {
    local add del up svc
    rm -rf "$A"; mkdir -p "$A"
    state "$A"
    changed_files

    echo '#!/bin/bash'

    # I repository vanno prima dei pacchetti
    section emit_files < <(grep -E '^(/etc/apt/|/usr/share/keyrings/)' "$A/emit")

    add=$(comm -13 "$B/manual" "$A/manual" | comm -23 - "$B/pkgs" | xargs)
    del=$(comm -23 "$B/pkgs" "$A/pkgs" | xargs)
    up=$(awk -F'\t' 'NR==FNR {v[$1]=$2; next} ($1 in v) && v[$1]!=$2 {print $1}' "$B/vers" "$A/vers" | xargs)
    if [ -n "$add$del$up" ]; then
        printf '\nexport DEBIAN_FRONTEND=noninteractive\n'    # niente domande da debconf
        [ -n "$add$up" ] && echo 'apt-get update'
        [ -n "$up" ]  && echo "apt-get install -y --only-upgrade $up"
        [ -n "$add" ] && echo "apt-get install -y $add"
        [ -n "$del" ] && echo "apt-get purge -y $del"
    fi

    # Gli utenti vanno prima dei file, che possono appartenere a utenti nuovi
    section users
    section new_dirs
    section emit_files < <(grep -vE '^(/etc/apt/|/usr/share/keyrings/)' "$A/emit")
    section links
    section removed
    section perms
    section caps

    svc=$(services)
    if [ -n "$svc" ] || grep -q '^/etc/systemd/' "$A/emit"; then
        printf '\nsystemctl daemon-reload\n'
        [ -n "$svc" ] && printf '%s\n' "$svc"
    fi

    firewall 4
    firewall 6
    section apply
    section todo
    if [ -s "$S/extra.sh" ]; then
        echo; cat "$S/extra.sh"
    fi
}

# ------------------------------------------------------------------- comandi

die() { echo "$*" >&2; exit 1; }

lock() {            # preview -f e build possono girare insieme da due terminali
    [ -f "$B/sums" ] || die "Manca lo snapshot: esegui prima 'bash $0 start'"
    exec 9> "$S/lock"
    flock 9
}

known() { grep -qxF -- "$1" "$GEN"; }

generate() {        # -> $S/out
    local sum
    umask 077       # lo script contiene gli hash delle password
    touch "$GEN"
    build > "$S/out" || exit 1
    sum=$(md5sum < "$S/out"); sum=${sum%% *}
    known "$sum" || echo "$sum" >> "$GEN"
    bash -n "$S/out" || exit 1
}

save() {            # $1 = file da creare
    local dest sum i=1
    dest=$(readlink -f -- "$1") && [ ! -d "$dest" ] || die "Percorso non valido: $1"
    touch "$GEN"
    if [ -e "$dest" ]; then
        sum=$(md5sum < "$dest"); sum=${sum%% *}
        known "$dest" || known "$sum" ||
            die "$1 esiste gia' e non e' stato creato da hardsnap: scegli un altro nome"
        known "$sum" && sum=
    fi
    known "$dest" || echo "$dest" >> "$GEN"
    generate
    if [ -n "${sum:-}" ]; then      # corretto a mano: non si sovrascrive
        while [ -e "$dest.$i.bak" ]; do i=$((i + 1)); done
        mv "$dest" "$dest.$i.bak" || exit 1
        echo "Versione precedente salvata in $dest.$i.bak"
    fi
    cat "$S/out" > "$dest" && chmod 700 "$dest" || exit 1
    # con sudo il file va all'utente vero, che cosi' puo' scaricarlo via scp
    [ -n "${SUDO_UID:-}" ] && chown "$SUDO_UID:${SUDO_GID:-$SUDO_UID}" "$dest"
    echo "Creato $dest: rileggilo prima di consegnarlo."
    grep -n '^# TODO' "$dest" | sed 's/^/  riga /'
}

# Colora lo script $2 segnando le differenze da $1. Con $3=1 mostra solo quelle
# (anche le righe sparite), precedute dal file a cui appartengono.
show() {
    diff --old-line-format='-%L' --new-line-format='+%L' --unchanged-line-format=' %L' "$1" "$2" |
    tr -d '\000-\010\013-\037\177' |
    awk -v live="${3:-0}" '
        BEGIN {dim="\033[90m"; blue="\033[1;34m"; off="\033[0m"}
        {
            k=substr($0,1,1); l=substr($0,2); c=""; opener=0; close_=0
            if (k == "-") {
                if (!live) next
                c="\033[31m"
            } else if (end != "") {
                if (l == end) {close_=1; c=dim}
                else if (l ~ /^[ \t]*(#|$)/) c=dim
            } else if (match(l, /<<\047FINE_[A-Z]+\047$/)) {
                end=substr(l, RSTART+3, RLENGTH-4); file=l; opener=1; c=blue
            } else if (l ~ /^# TODO/) c="\033[1;33m"
            else if (l ~ /^#/) c=dim
            if (!live || k != " ") {
                if (live && end != "" && file != "" && !opener) print "  " blue file off
                file=""
                print (k == "+" ? "\033[1;32m+" off : k) " " c l off
            }
            if (close_) {end=""; file=""}
        }'
}

preview() {
    local n
    ( lock; generate; cp "$S/out" "$S/new" ) || exit 1
    # in una pipe o in un file: lo script e basta
    [ -t 1 ] || { cat "$S/new"; return; }
    [ -f "$S/seen" ] || cp "$S/new" "$S/seen"
    if command -v less > /dev/null; then
        show "$S/seen" "$S/new" | LC_ALL=C.UTF-8 less -RFX
    else
        show "$S/seen" "$S/new"
    fi
    mv "$S/new" "$S/seen"
    n=$(grep -c '^# TODO' "$S/seen")
    echo "--- $(wc -l < "$S/seen") righe, $n TODO (+ = novita' dall'ultima preview)"
}

follow() {
    ( lock; generate; cp "$S/out" "$S/live" ) || exit 1
    show "$S/live" "$S/live"
    echo "--- in attesa di modifiche (Ctrl+C per uscire)"
    while sleep 2; do
        ( lock; generate; cp "$S/out" "$S/live.new" ) || continue
        cmp -s "$S/live" "$S/live.new" && continue
        echo "--- $(date +%H:%M:%S)"
        show "$S/live" "$S/live.new" 1
        mv "$S/live.new" "$S/live"
    done
}

extra() {
    local e
    [ -d "$S" ] || die "Manca lo snapshot: esegui prima 'bash $0 start'"
    for e in "${EDITOR:-}" nano vim vi; do
        [ -n "$e" ] && command -v "${e%% *}" > /dev/null && { LC_ALL=C.UTF-8 $e "$S/extra.sh"; return; }
    done
    die "Nessun editor: aggiungi i comandi con  echo 'COMANDO' >> $S/extra.sh"
}

reset() {
    local ans
    printf "Cancello lo snapshot in %s? Le modifiche gia' fatte non finiranno nello script [s/N] " "$S"
    read -r ans
    case "$ans" in [sS]|[sS][iI]) ;; *) die "Annullato" ;; esac
    # "generated" serve ancora per riconoscere i vecchi script
    [ ! -d "$S" ] || find "$S" -mindepth 1 -maxdepth 1 ! -name generated ! -name hardsnap.sh -exec rm -rf {} +
    start
}

case "${1:-} ${2:-}" in
    "start ")      start ;;
    "preview ")    preview ;;
    "preview -f")  follow ;;
    "extra ")      extra ;;
    "reset ")      reset ;;
    "build -")
        lock
        [ -z "${HARDSNAP_OUT:-}" ] || grep -qsxF -- "$(readlink -f "$HARDSNAP_OUT")" "$GEN" ||
            readlink -f "$HARDSNAP_OUT" >> "$GEN"
        generate
        cat "$S/out" ;;
    "build "*)     lock; save "${2:-hardening.sh}" ;;
    *) die "Uso: bash $0 start | preview [-f] | extra | build [FILE] | reset" ;;
esac
