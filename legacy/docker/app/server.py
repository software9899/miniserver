import os, json, time, secrets, hashlib, hmac, threading, socket, http.client, urllib.parse, urllib.request, tarfile, shutil, re, shlex
from pathlib import Path
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler

ROOT = Path(os.environ.get('DATA_ROOT', '/srv'))
HOST_ROOT = os.environ.get('HOST_DATA_ROOT', str(ROOT))
NETWORK = os.environ.get('DOCKER_NETWORK', 'homeserver-web')
PASSWORD = os.environ.get('ADMIN_PASSWORD', '')
LOCK = threading.RLock()
SESSIONS = {}
ATTEMPTS = {}
STATIC = Path(__file__).parent / 'static'
for folder in ('projects', 'state', 'site-data', 'backups'):
    (ROOT / folder).mkdir(parents=True, exist_ok=True)

class UnixConnection(http.client.HTTPConnection):
    def connect(self):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.settimeout(180)
        self.sock.connect(getattr(self, 'socket_path', os.environ.get('DOCKER_SOCKET', '/var/run/docker.sock')))

def docker(method, path, body=None, raw=False):
    conn = UnixConnection('localhost', timeout=180)
    payload = json.dumps(body).encode() if body is not None else None
    try:
        conn.request(method, '/v1.44' + path, payload, {'Content-Type':'application/json'})
        response = conn.getresponse()
        data = response.read()
        status = response.status
    finally:
        conn.close()
    if status >= 400:
        raise ValueError('Docker: ' + data.decode(errors='replace')[:800])
    return data if raw else (json.loads(data) if data else {})

def state():
    path = ROOT / 'state/sites.json'
    return json.loads(path.read_text()) if path.exists() else []

def save(sites):
    path = ROOT / 'state/sites.json'
    temp = path.with_suffix('.tmp')
    temp.write_text(json.dumps(sites, ensure_ascii=False, indent=2))
    temp.replace(path)

def container(site):
    return 'homeserver-site-' + site['id']

def inspect(site):
    return docker('GET', '/containers/' + container(site) + '/json')

def exists(site):
    try:
        return inspect(site)
    except ValueError as exc:
        if 'No such container' in str(exc):
            return None
        raise

def validate(body, current, project_root=None):
    project_root = project_root or ROOT / 'projects'
    name = str(body.get('name', '')).strip()
    if not re.fullmatch(r'[a-z][a-z0-9-]{0,39}', name):
        raise ValueError('ชื่อเว็บต้องเป็น a-z, 0-9 หรือขีดกลาง และเริ่มด้วยตัวอักษร')
    if any(s['id'] == name for s in current):
        raise ValueError('ชื่อเว็บไซต์นี้ถูกใช้แล้ว')
    project = str(body.get('project', name)).strip()
    if ':' in project or ':' in HOST_ROOT:
        raise ValueError('ชื่อโฟลเดอร์ต้องไม่มี colon')
    path = (project_root / project).resolve()
    if not path.is_relative_to(project_root.resolve()) or path == project_root.resolve():
        raise ValueError('โฟลเดอร์ต้องอยู่ภายใน projects')
    if not path.is_dir():
        raise ValueError('ไม่พบโฟลเดอร์ใน projects: ' + project)
    port = int(body.get('port', 8081))
    inner = int(body.get('container_port', 80))
    memory = int(body.get('memory', 256))
    if not 1024 <= port <= 65535 or port in (8080, 8090) or any(s['port'] == port for s in current):
        raise ValueError('พอร์ตไม่ถูกต้องหรือถูกใช้แล้ว')
    if not 1 <= inner <= 65535 or not 64 <= memory <= 4096:
        raise ValueError('ตรวจสอบพอร์ตภายในและ RAM (64–4096 MB)')
    domain = str(body.get('domain', '')).strip().lower()
    if domain and not re.fullmatch(r'(?=.{1,253}$)[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?', domain):
        raise ValueError('ใส่เฉพาะชื่อโดเมน ไม่ต้องมี https:// หรือ path')
    if domain and any(s['domain'] == domain for s in current):
        raise ValueError('โดเมนนี้ถูกใช้แล้ว')
    kind = body.get('kind', 'static')
    if kind not in ('static', 'custom'):
        raise ValueError('ชนิดเว็บไม่ถูกต้อง')
    image = 'nginx:stable-alpine' if kind == 'static' else str(body.get('image', '')).strip()
    if not image or len(image) > 255 or any(c.isspace() for c in image):
        raise ValueError('กรุณาระบุ Docker image ที่รองรับ ARM64')
    return dict(id=name, name=name, project=project, port=port, container_port=80 if kind == 'static' else inner,
                memory=memory, domain=domain, kind=kind, image=image, command=str(body.get('command', '')).strip() if kind == 'custom' else '')

def create(site):
    try:
        docker('GET', '/images/' + urllib.parse.quote(site['image'], safe='') + '/json')
    except ValueError as exc:
        if 'No such image' not in str(exc):
            raise
        stream = docker('POST', '/images/create?fromImage=' + urllib.parse.quote(site['image'], safe=''), raw=True)
        for line in stream.splitlines():
            entry = json.loads(line)
            if entry.get('error'):
                raise ValueError('Image download failed: ' + entry['error'])
    target = '/usr/share/nginx/html' if site['kind'] == 'static' else '/workspace'
    data = ROOT / 'site-data' / site['id']
    data.mkdir(exist_ok=True)
    bindings = [f"{HOST_ROOT}/projects/{site['project']}:{target}:ro", f"{HOST_ROOT}/site-data/{site['id']}:/data"]
    port = str(site['container_port']) + '/tcp'
    config = {'Image':site['image'], 'Labels':{'homeserver.managed':'true'},
              'ExposedPorts':{port:{}}, 'HostConfig':{
                  'Binds':bindings, 'Memory':site['memory']*1024*1024, 'NanoCpus':1000000000,
                  'PidsLimit':256, 'RestartPolicy':{'Name':'unless-stopped'}, 'NetworkMode':NETWORK,
                  'SecurityOpt':['no-new-privileges:true'],
                  'PortBindings':{port:[{'HostIp':'127.0.0.1','HostPort':str(site['port'])}]},
                  'LogConfig':{'Type':'json-file','Config':{'max-size':'10m','max-file':'3'}}}}
    if site['kind'] == 'custom':
        config['WorkingDir'] = '/workspace'
    if site['command']:
        config['Cmd'] = shlex.split(site['command'])
    docker('POST', '/containers/create?name=' + container(site), config)

def sync_proxy(sites):
    routes = []
    for site in sites:
        if site['domain']:
            routes.append({'match':[{'host':[site['domain']]}], 'handle':[{'handler':'reverse_proxy','upstreams':[{'dial':container(site)+':'+str(site['container_port'])}]}], 'terminal':True})
    routes.append({'handle':[{'handler':'static_response','status_code':404,'body':'No website configured for this hostname.'}]})
    config = {'admin':{'listen':'unix//run/caddy/admin.sock'}, 'apps':{'http':{'servers':{'web':{'listen':[':80'],'routes':routes}}}}}
    conn = UnixConnection('localhost')
    conn.socket_path = os.environ.get('CADDY_SOCKET', '/run/caddy/admin.sock')
    try:
        conn.request('POST', '/load', json.dumps(config).encode(), {'Content-Type':'application/json'})
        response = conn.getresponse()
        data = response.read()
        if response.status >= 400:
            raise ValueError(data.decode(errors='replace'))
    finally:
        conn.close()


def proxy_result(sites):
    try:
        sync_proxy(sites)
        return ''
    except Exception as exc:
        return 'บันทึกแล้ว แต่ตั้งค่า gateway ไม่สำเร็จ: ' + str(exc)

def stop_running(sites):
    running = []
    try:
        for site in sites:
            info = exists(site)
            if info and info['State']['Running']:
                docker('POST', '/containers/' + container(site) + '/stop?t=30')
                running.append(site)
        return running
    except Exception:
        for site in running:
            docker('POST', '/containers/' + container(site) + '/start')
        raise

def backup_filter(member):
    if not (member.isfile() or member.isdir()):
        raise ValueError('Backup ไม่รองรับ symlink หรือ special file: ' + member.name)
    return member

def backup():
    with LOCK:
        sites = state()
        running = stop_running(sites)
        name = time.strftime('backup-%Y%m%d-%H%M%S-') + secrets.token_hex(3) + '.tar.gz'
        dest = ROOT / 'backups' / name
        try:
            with tarfile.open(str(dest) + '.partial', 'w:gz', dereference=False) as archive:
                for folder in ('state', 'projects', 'site-data'):
                    archive.add(ROOT / folder, arcname=folder, filter=backup_filter)
            Path(str(dest) + '.partial').replace(dest)
            (ROOT / 'state/last-backup').write_text(str(time.time()))
        finally:
            Path(str(dest) + '.partial').unlink(missing_ok=True)
            for site in running:
                docker('POST', '/containers/' + container(site) + '/start')
        return name

def restore(name):
    if not re.fullmatch(r'backup-[\w-]+\.tar\.gz', name):
        raise ValueError('ชื่อ backup ไม่ถูกต้อง')
    archive_path = ROOT / 'backups' / name
    if not archive_path.is_file():
        raise ValueError('ไม่พบ backup')
    stage = ROOT / ('restore-' + secrets.token_hex(6))
    stage.mkdir()
    try:
        with tarfile.open(archive_path) as archive:
            members = archive.getmembers()
            for member in members:
                path = Path(member.name)
                if path.is_absolute() or '..' in path.parts or not path.parts or path.parts[0] not in ('projects','state','site-data') or not (member.isfile() or member.isdir()):
                    raise ValueError('Backup มี path หรือชนิดไฟล์ที่ไม่ปลอดภัย')
            if sum(m.size for m in members) > shutil.disk_usage(ROOT).free:
                raise ValueError('พื้นที่ไม่พอสำหรับกู้คืน')
            archive.extractall(stage, members=members)
        restored = json.loads((stage / 'state/sites.json').read_text())
        if not all((stage / p).is_dir() for p in ('state','projects','site-data')):
            raise ValueError('Backup ไม่ครบ')
        # Backups are locally generated; validate configuration before any mutation.
        checked = []
        for entry in restored:
            if entry.get('id') != entry.get('name'):
                raise ValueError('Invalid site ID')
            checked.append(validate(entry, checked, stage / 'projects'))
        restored = checked
        safety_backup = backup()  # Safety snapshot before replacing current data.
        try:
            old = state()
            stop_running(old)
            for site in old:
                if exists(site):
                    docker('DELETE', '/containers/' + container(site))
            for folder in ('state','projects','site-data'):
                # These directories are bind mounts: replace contents, never the mount itself.
                for child in (ROOT / folder).iterdir():
                    if child.is_dir() and not child.is_symlink(): shutil.rmtree(child)
                    else: child.unlink()
                for child in (stage / folder).iterdir():
                    shutil.move(str(child), ROOT / folder / child.name)
            save(restored)
            for site in restored:
                create(site)
                docker('POST', '/containers/' + container(site) + '/start')
            return proxy_result(restored)
        except Exception as exc:
            raise ValueError('กู้คืนยังไม่สมบูรณ์: ' + str(exc) + ' | ข้อมูลก่อนกู้คืนอยู่ใน ' + safety_backup) from exc
    finally:
        shutil.rmtree(stage, ignore_errors=True)

def metrics():
    info = docker('GET', '/info')
    usage = shutil.disk_usage(ROOT / 'projects')
    return {'cpus':info.get('NCPU'), 'memory_total':info.get('MemTotal'), 'disk_total':usage.total, 'disk_free':usage.free,
            'note':'CPU และ RAM เป็นทรัพยากร Linux VM ของ Docker; พื้นที่เป็น filesystem ที่เก็บข้อมูล'}

def summary():
    sites = state()
    for site in sites:
        try:
            info = exists(site)
            site['status'] = info['State']['Status'] if info else 'missing'
            site['error'] = info['State'].get('Error','') if info else ''
        except Exception as exc:
            site['status'], site['error'] = 'unavailable', str(exc)
    try:
        system = metrics()
    except Exception as exc:
        system = {'error':str(exc)}
    backups = [{'name':p.name,'size':p.stat().st_size} for p in sorted((ROOT/'backups').glob('*.tar.gz'),reverse=True)]
    return {'sites':sites, 'system':system, 'backups':backups,
            'projects':sorted(p.name for p in (ROOT/'projects').iterdir() if p.is_dir())}

class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        pass  # Avoid recording credentials or request bodies.
    def send(self, status, data, content_type='application/json', cookie=None):
        encoded = json.dumps(data,ensure_ascii=False).encode() if content_type == 'application/json' else data
        self.send_response(status)
        self.send_header('Content-Type',content_type)
        self.send_header('Content-Length',str(len(encoded)))
        self.send_header('Cache-Control','no-store')
        self.send_header('X-Content-Type-Options','nosniff')
        self.send_header('X-Frame-Options','DENY')
        self.send_header('Content-Security-Policy',"default-src 'self'; style-src 'self'; script-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'")
        if cookie:
            self.send_header('Set-Cookie',cookie)
        self.end_headers()
        self.wfile.write(encoded)
    def session(self):
        cookies = dict(part.strip().split('=',1) for part in self.headers.get('Cookie','').split(';') if '=' in part)
        token = cookies.get('session','')
        expiry = SESSIONS.get(token,0)
        return token if expiry > time.time() else None
    def do_GET(self):
        path = urllib.parse.urlparse(self.path).path
        if path == '/healthz':
            return self.send(200,{'ok':True})
        if not path.startswith('/api/'):
            filename = {'/':'index.html','/app.js':'app.js','/style.css':'style.css'}.get(path)
            if not filename:
                return self.send(404,{'error':'Not found'})
            mime = {'html':'text/html; charset=utf-8','js':'text/javascript; charset=utf-8','css':'text/css; charset=utf-8'}[filename.split('.')[-1]]
            return self.send(200,(STATIC/filename).read_bytes(),mime)
        if not self.session():
            return self.send(401,{'error':'กรุณาเข้าสู่ระบบ'})
        try:
            if path == '/api/state':
                with LOCK:
                    result = summary()
                return self.send(200,result)
            match = re.fullmatch(r'/api/sites/([a-z0-9-]+)/(logs|stats)',path)
            if match:
                site = next((s for s in state() if s['id']==match[1]),None)
                if not site:
                    raise ValueError('ไม่พบเว็บไซต์')
                if match[2]=='stats':
                    return self.send(200,docker('GET','/containers/'+container(site)+'/stats?stream=false'))
                raw = docker('GET','/containers/'+container(site)+'/logs?stdout=true&stderr=true&tail=200',raw=True)
                chunks=[]
                while len(raw)>=8 and raw[0] in (0,1,2) and raw[1:4]==b'\0\0\0':
                    length=int.from_bytes(raw[4:8],'big'); chunks.append(raw[8:8+length]); raw=raw[8+length:]
                return self.send(200,{'logs':(b''.join(chunks)+raw).decode(errors='replace')})
            return self.send(404,{'error':'Not found'})
        except Exception as exc:
            self.send(400,{'error':str(exc)})
    def do_POST(self):
        try:
            if self.headers.get('X-Homeserver') != '1' or self.headers.get('Content-Type','').split(';')[0] != 'application/json':
                return self.send(403,{'error':'Invalid request origin'})
            length = int(self.headers.get('Content-Length',0))
            if not 0 < length <= 32768:
                raise ValueError('Invalid body size')
            body = json.loads(self.rfile.read(length))
            if self.path == '/api/login':
                now=time.time(); ip=self.client_address[0]
                history=[t for t in ATTEMPTS.get(ip,[]) if t>now-300]
                if len(history)>=10:
                    return self.send(429,{'error':'ลองใหม่ใน 5 นาที'})
                if not hmac.compare_digest(hashlib.sha256(str(body.get('password','')).encode()).digest(),hashlib.sha256(PASSWORD.encode()).digest()):
                    ATTEMPTS[ip]=history+[now]
                    return self.send(401,{'error':'รหัสผ่านไม่ถูกต้อง'})
                ATTEMPTS.pop(ip,None)
                for token, expiry in list(SESSIONS.items()):
                    if expiry < now: SESSIONS.pop(token,None)
                token=secrets.token_urlsafe(32); SESSIONS[token]=now+43200
                return self.send(200,{'ok':True},cookie='session='+token+'; HttpOnly; SameSite=Strict; Path=/; Max-Age=43200')
            token=self.session()
            if not token:
                return self.send(401,{'error':'กรุณาเข้าสู่ระบบ'})
            with LOCK:
                if self.path == '/api/logout':
                    SESSIONS.pop(token,None)
                    return self.send(200,{'ok':True},cookie='session=; HttpOnly; SameSite=Strict; Path=/; Max-Age=0')
                if self.path == '/api/sites':
                    sites=state(); site=validate(body,sites)
                    create(site)
                    sites.append(site); save(sites)
                    docker('POST','/containers/'+container(site)+'/start')
                    return self.send(200,{'ok':True,'warning':proxy_result(sites)})
                match=re.fullmatch(r'/api/sites/([a-z0-9-]+)/(start|stop|restart|domain)',self.path)
                if match:
                    sites=state(); site=next((s for s in sites if s['id']==match[1]),None)
                    if not site: raise ValueError('ไม่พบเว็บไซต์')
                    if match[2]=='domain':
                        changed=validate(dict(site,domain=body.get('domain','')),[s for s in sites if s['id']!=site['id']])
                        site['domain']=changed['domain']; save(sites)
                        return self.send(200,{'ok':True,'warning':proxy_result(sites)})
                    if match[2]=='start' and not exists(site): create(site)
                    docker('POST','/containers/'+container(site)+'/'+match[2]+('?t=30' if match[2] in ('stop','restart') else ''))
                    return self.send(200,{'ok':True})
                if self.path == '/api/backup':
                    return self.send(200,{'name':backup()})
                if self.path == '/api/restore':
                    if body.get('confirm') != 'RESTORE': raise ValueError('ต้องยืนยัน RESTORE')
                    return self.send(200,{'ok':True,'warning':restore(str(body.get('name','')))})
                if self.path == '/api/proxy':
                    sync_proxy(state()); return self.send(200,{'ok':True})
                self.send(404,{'error':'Not found'})
        except Exception as exc:
            self.send(400,{'error':str(exc)})

def maintenance():
    interval=max(1,int(os.environ.get('BACKUP_INTERVAL_HOURS','24')))*3600
    marker = ROOT / 'state/last-backup'
    last = float(marker.read_text()) if marker.exists() else time.time()
    while True:
        time.sleep(30)
        try:
            with LOCK:
                sync_proxy(state())
            if time.time()-last >= interval:
                backup(); last=time.time()
        except Exception as exc:
            print('Maintenance:',str(exc),flush=True)

if __name__=='__main__':
    if len(PASSWORD)<16:
        raise SystemExit('ADMIN_PASSWORD must be at least 16 characters. Run scripts/setup.py.')
    if not (ROOT/'state/sites.json').exists(): save([])
    threading.Thread(target=maintenance,daemon=True).start()
    ThreadingHTTPServer(('0.0.0.0',8080),Handler).serve_forever()
