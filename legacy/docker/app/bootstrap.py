"""Create the bundled example once, using the authenticated manager API."""
import http.cookiejar
import json
import os
from pathlib import Path
import urllib.request

marker = Path('/srv/state/welcome-initialized')
if not marker.exists():
    client = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))
    def request(path, body=None):
        req = urllib.request.Request('http://127.0.0.1:8080/api'+path,
            data=json.dumps(body).encode() if body is not None else None,
            headers={'Content-Type':'application/json','X-Homeserver':'1'})
        with client.open(req, timeout=300) as response:
            return json.load(response)
    request('/login', {'password':os.environ['ADMIN_PASSWORD']})
    if not request('/state')['sites']:
        request('/sites', {'name':'welcome','project':'welcome','port':8081})
    request('/logout', {})
    marker.write_text('initialized\n')
    print('เว็บไซต์ตัวอย่าง: http://127.0.0.1:8081')
