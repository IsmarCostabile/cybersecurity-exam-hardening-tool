import os

os.makedirs('images', exist_ok=True)

with open('user_images.log') as fp:
    for i, line in enumerate(fp):
        line = line.strip()
        if not line:
            continue
        url = 'http://got-magic.challs.olicyber.it/uploads/' + line
        cmd = f'curl -s "{url}" -o "images/{i}"'
        print("da eseguire: " + cmd)
        os.system(cmd)
