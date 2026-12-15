#!/usr/bin/env python3
"""Basi di Python: esempi pronti da copiare. Esegui con: python3 python_basi.py"""

import os
import subprocess
import sys
import tempfile

# ============================================================
# 1. VARIABILI E TIPI
# ============================================================
intero = 42
decimale = 3.14
stringa = "ciao"
booleano = True
niente = None

print(type(intero))              # <class 'int'>

# ============================================================
# 2. CONVERSIONI
# ============================================================
s = str(42)                      # intero  -> stringa  "42"
n = int("42")                    # stringa -> intero   42
f = float("3.14")                # stringa -> decimale 3.14
h = hex(255)                     # intero  -> esadecimale "0xff"
b = bin(5)                       # intero  -> binario     "0b101"
da_hex = int("ff", 16)           # esadecimale -> intero  255
codice = ord("A")                # carattere -> codice    65
carattere = chr(65)              # codice -> carattere    "A"
in_bytes = "ciao".encode()       # stringa -> bytes       b"ciao"
da_bytes = b"ciao".decode()      # bytes -> stringa       "ciao"

# ============================================================
# 3. STRINGHE
# ============================================================
nome = "Mario"
eta = 25

# Concatenazione: con + servono tutte stringhe, quindi si usa str()
print("Nome: " + nome + ", eta: " + str(eta))

# f-string: converte da sola, di solito e' la scelta piu' comoda
print(f"Nome: {nome}, eta: {eta}")

print("A" * 10)                  # ripetizione: AAAAAAAAAA
print(len(nome))                 # lunghezza: 5
print(nome.upper(), nome.lower())
print(nome[0], nome[-1])         # primo e ultimo carattere
print(nome[1:3])                 # dall'indice 1 al 2: "ar"
print("  spazi  ".strip())       # toglie spazi e \n ai bordi
print("a,b,c".split(","))        # ['a', 'b', 'c']
print("-".join(["a", "b"]))      # "a-b"
print("ciao".replace("c", "m"))  # "miao"
print("ar" in nome)              # True

# ============================================================
# 4. INPUT DA TASTIERA E ARGOMENTI
# ============================================================
# input() restituisce sempre una stringa
# nome = input("Come ti chiami? ")
# numero = int(input("Inserisci un numero: "))

print(sys.argv[0])               # nome dello script
if len(sys.argv) > 1:
    print("Primo argomento:", sys.argv[1])

# ============================================================
# 5. CONDIZIONI
# ============================================================
if eta >= 18 and nome != "":
    print("maggiorenne")
elif eta == 17:
    print("quasi")
else:
    print("minorenne")

# ============================================================
# 6. CICLI
# ============================================================
for i in range(5):               # 0 1 2 3 4
    print(i)

for i in range(1, 10, 2):        # da 1 a 9, passo 2: 1 3 5 7 9
    print(i)

for lettera in "abc":
    print(lettera)

for indice, valore in enumerate(["x", "y"]):
    print(indice, valore)

contatore = 0
while True:
    contatore += 1
    if contatore == 2:
        continue                 # salta al giro successivo
    if contatore > 3:
        break                    # esce dal ciclo
    print("giro", contatore)

# ============================================================
# 7. LISTE, DIZIONARI, TUPLE, SET
# ============================================================
porte = [22, 80, 443]
porte.append(8080)               # aggiunge in fondo
porte.remove(80)                 # rimuove per valore
print(porte, len(porte), 22 in porte)

quadrati = [x * x for x in range(5)]   # list comprehension
print(quadrati)

servizi = {"ssh": 22, "http": 80}
servizi["https"] = 443
print(servizi["ssh"])
print(servizi.get("ftp", "non trovato"))  # nessun errore se manca
for chiave, valore in servizi.items():
    print(f"{chiave} -> {valore}")

punto = (10, 20)                 # tupla: non modificabile
x, y = punto
unici = {1, 1, 2}                # set: niente duplicati, {1, 2}

# ============================================================
# 8. FUNZIONI
# ============================================================
def somma(a, b=10):              # b vale 10 se non viene passato
    return a + b


print(somma(1, 2), somma(5))     # 3 15

# ============================================================
# 9. ESEGUIRE COMANDI SULLA MACCHINA
# ============================================================
# flush=True: svuota il buffer, cosi' l'output resta nell'ordine giusto
print("--- comandi ---", flush=True)

# os.system: stampa l'output a schermo, restituisce solo lo stato (0 = ok)
stato = os.system("whoami")
print("stato:", stato)

# os.popen: per salvare l'output in una variabile
utente = os.popen("whoami").read().strip()
print("utente:", utente)

# subprocess.run: il modo consigliato, con output, errori e codice di uscita
ris = subprocess.run(["uname", "-a"], capture_output=True, text=True)
print("stdout:", ris.stdout.strip())
print("stderr:", ris.stderr.strip())
print("codice di uscita:", ris.returncode)

# shell=True serve per pipe, redirezioni, * e variabili della shell
ris = subprocess.run("cat /etc/passwd | wc -l", shell=True,
                     capture_output=True, text=True)
print("utenti in /etc/passwd:", int(ris.stdout))

# ATTENZIONE: command injection!
# Con os.system o shell=True, l'input dell'utente puo' contenere altri comandi:
#   host = "127.0.0.1; id"
#   os.system("ping -c 1 " + host)               # VULNERABILE: esegue anche id
#   subprocess.run(["ping", "-c", "1", host])    # ok: host e' un solo argomento

# ============================================================
# 10. FILE
# ============================================================
# "r" legge, "w" sovrascrive, "a" aggiunge in fondo, "rb"/"wb" per i bytes
percorso = os.path.join(tempfile.gettempdir(), f"python_basi_{os.getpid()}.txt")

with open(percorso, "w") as file:
    file.write("prima riga\n")

with open(percorso, "a") as file:
    file.write("seconda riga\n")

with open(percorso) as file:
    for riga in file:
        print(riga.strip())

print(os.path.exists(percorso))  # True
os.remove(percorso)              # cancella il file

# ============================================================
# 11. ERRORI
# ============================================================
try:
    int("abc")
except ValueError as errore:
    print("Conversione fallita:", errore)
finally:
    print("eseguito sempre")

# sys.exit(1)                    # termina lo script con codice di uscita 1
