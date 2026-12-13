import os, tempfile, unittest, json, tarfile, io, threading, urllib.request, urllib.error, http.cookiejar
from pathlib import Path
from unittest.mock import patch

BOOT = tempfile.TemporaryDirectory()
os.environ['DATA_ROOT'] = BOOT.name
os.environ['ADMIN_PASSWORD'] = 'test-only-password-for-suite'
from app import server as app

class FakeDocker:
    def __init__(self):
        self.containers = {}
        self.calls = []
    def __call__(self, method, path, body=None, raw=False):
        self.calls.append((method,path,body))
        if path == '/info': return {'NCPU':4,'MemTotal':4294967296}
        if path.startswith('/images/'): return {}
        if path.startswith('/containers/create?name='):
            name=path.split('=',1)[1]
            if name in self.containers: raise ValueError('Docker: conflict')
            self.containers[name]={'State':{'Running':False,'Status':'created','Error':''},'Config':body}
            return {'Id':name}
        parts=path.split('/')
        name=parts[2]
        if name not in self.containers: raise ValueError('Docker: No such container')
        if method=='DELETE': del self.containers[name]; return {}
        action=parts[-1].split('?')[0]
        if action=='json': return self.containers[name]
        if action in ('start','restart','stop'):
            running=action!='stop'
            self.containers[name]['State']={'Running':running,'Status':'running' if running else 'exited','Error':''}
            return {}
        if action=='logs': return b'\x01\x00\x00\x00\x00\x00\x00\x05hello'
        if action=='stats': return {'memory_stats':{'usage':1234}}
        raise AssertionError((method,path))

class ServerFixture:
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory()
        self.root=Path(self.temp.name)
        for folder in ('state','backups','site-data','projects/welcome'):
            (self.root/folder).mkdir(parents=True)
        (self.root/'projects/welcome/index.html').write_text('original')
        self.fake=FakeDocker()
        self.patches=[patch.object(app,'ROOT',self.root),patch.object(app,'HOST_ROOT',str(self.root)),patch.object(app,'docker',self.fake),patch.object(app,'sync_proxy')]
        for p in self.patches:p.start()
        app.save([])
    def tearDown(self):
        for p in reversed(self.patches):p.stop()
        self.temp.cleanup()
    def add(self):
        site=app.validate({'name':'welcome','project':'welcome'},[])
        app.create(site);app.save([site]);self.fake('POST','/containers/'+app.container(site)+'/start')
        return site
class ServerTests(ServerFixture, unittest.TestCase):
    def test_traversal_rejected(self):
        with self.assertRaises(ValueError):app.validate({'name':'web','project':'../state'},[])
    def test_symlink_escape_rejected(self):
        (self.root/'projects/escape').symlink_to(self.root/'state')
        with self.assertRaises(ValueError):app.validate({'name':'web','project':'escape'},[])
    def test_reserved_port_rejected(self):
        with self.assertRaises(ValueError):app.validate({'name':'web','project':'welcome','port':8080},[])
    def test_duplicate_port_and_domain_rejected(self):
        site=self.add()
        with self.assertRaises(ValueError):app.validate({'name':'second','project':'welcome'},[site])
        with self.assertRaises(ValueError):app.validate({'name':'second','project':'welcome','port':8082,'domain':'https://bad.example'},[])
    def test_container_is_bounded_and_local(self):
        site=self.add();config=self.fake.containers[app.container(site)]['Config']
        self.assertEqual(config['HostConfig']['PortBindings']['80/tcp'][0]['HostIp'],'127.0.0.1')
        self.assertEqual(config['HostConfig']['Memory'],256*1024*1024)
        self.assertNotIn('/var/run/docker.sock',str(config))
        self.assertTrue(config['HostConfig']['Binds'][0].endswith(':ro'))
    def test_summary_reports_real_state(self):
        self.add();data=app.summary()
        self.assertEqual(data['sites'][0]['status'],'running')
        self.assertEqual(data['system']['cpus'],4)
    def test_backup_restore_roundtrip(self):
        site=self.add();(self.root/'site-data/welcome/records.json').write_text('[1]')
        name=app.backup()
        self.assertTrue(self.fake.containers[app.container(site)]['State']['Running'])
        (self.root/'projects/welcome/index.html').write_text('changed')
        (self.root/'site-data/welcome/records.json').write_text('[2]')
        app.restore(name)
        self.assertEqual((self.root/'projects/welcome/index.html').read_text(),'original')
        self.assertEqual((self.root/'site-data/welcome/records.json').read_text(),'[1]')
        self.assertTrue(self.fake.containers[app.container(site)]['State']['Running'])
        self.assertGreaterEqual(len(list((self.root/'backups').glob('*.tar.gz'))),2)
    def test_failed_backup_restarts_site(self):
        site=self.add();(self.root/'projects/welcome/link').symlink_to('/etc/passwd')
        with self.assertRaises(ValueError):app.backup()
        self.assertTrue(self.fake.containers[app.container(site)]['State']['Running'])
        self.assertFalse(list((self.root/'backups').iterdir()))
    def test_malicious_archive_rejected_without_stopping(self):
        site=self.add();name='backup-evil.tar.gz'
        with tarfile.open(self.root/'backups'/name,'w:gz') as tar:
            info=tarfile.TarInfo('../escape');info.size=1;tar.addfile(info,io.BytesIO(b'x'))
        with self.assertRaises(ValueError):app.restore(name)
        self.assertTrue(self.fake.containers[app.container(site)]['State']['Running'])
    def test_bad_configuration_restore_rejected(self):
        self.add();name=app.backup()
        staging=self.root/'bad';staging.mkdir()
        with tarfile.open(self.root/'backups'/name) as tar:tar.extractall(staging)
        config=json.loads((staging/'state/sites.json').read_text());config[0]['id']='../evil'
        (staging/'state/sites.json').write_text(json.dumps(config))
        with tarfile.open(self.root/'backups/backup-bad.tar.gz','w:gz') as tar:
            for folder in ('state','projects','site-data'):tar.add(staging/folder,arcname=folder)
        with self.assertRaises(ValueError):app.restore('backup-bad.tar.gz')

class HttpTests(ServerFixture, unittest.TestCase):
    def setUp(self):
        super().setUp()
        app.SESSIONS.clear();app.ATTEMPTS.clear()
        self.cookie = ''
    def request(self,path,body=None,header=True):
        from email.parser import Parser
        payload=json.dumps(body).encode() if body is not None else b''
        lines=[('POST' if body is not None else 'GET')+' '+path+' HTTP/1.0',
               'Host: 127.0.0.1:8080','Content-Type: application/json',
               'Content-Length: '+str(len(payload))]
        if header: lines.append('X-Homeserver: 1')
        if self.cookie: lines.append('Cookie: '+self.cookie)
        request=('\r\n'.join(lines)+'\r\n\r\n').encode()+payload
        class MemorySocket:
            def __init__(self): self.output=bytearray()
            def makefile(self,*args): return io.BytesIO(request)
            def sendall(self,data): self.output.extend(data)
        connection=MemorySocket()
        app.Handler(connection,('127.0.0.1',1234),object())
        head,data=bytes(connection.output).split(b'\r\n\r\n',1)
        status_line,header_bytes=head.split(b'\r\n',1)
        headers=Parser().parsestr(header_bytes.decode())
        if headers.get('Set-Cookie'): self.cookie=headers['Set-Cookie'].split(';')[0]
        return int(status_line.split()[1]),data,headers
    def test_authentication_csrf_and_logout(self):
        self.assertEqual(self.request('/api/state')[0],401)
        self.assertEqual(self.request('/api/login',{'password':app.PASSWORD},False)[0],403)
        self.assertEqual(self.request('/api/login',{'password':'wrong'})[0],401)
        code,body,headers=self.request('/api/login',{'password':app.PASSWORD})
        self.assertEqual(code,200);self.assertIn('HttpOnly',headers['Set-Cookie'])
        self.assertEqual(self.request('/api/state')[0],200)
        self.assertEqual(self.request('/api/logout',{})[0],200)
        self.assertEqual(self.request('/api/state')[0],401)
    def test_create_stop_start_logs_and_backup_endpoints(self):
        self.request('/api/login',{'password':app.PASSWORD})
        self.assertEqual(self.request('/api/sites',{'name':'welcome','project':'welcome'})[0],200)
        self.assertEqual(self.request('/api/sites/welcome/stop',{})[0],200)
        self.assertEqual(self.request('/api/sites/welcome/start',{})[0],200)
        code,body,_=self.request('/api/sites/welcome/logs');self.assertEqual(code,200);self.assertEqual(json.loads(body)['logs'],'hello')
        self.assertEqual(self.request('/api/backup',{})[0],200)
    def test_login_throttling(self):
        for _ in range(10):self.request('/api/login',{'password':'bad'})
        self.assertEqual(self.request('/api/login',{'password':app.PASSWORD})[0],429)
    def test_static_csp_and_missing_file(self):
        code,body,headers=self.request('/')
        self.assertEqual(code,200);self.assertIn(b'MiniServe',body)
        self.assertIn("frame-ancestors 'none'",headers['Content-Security-Policy'])
        self.assertEqual(self.request('/.env')[0],404)

if __name__=='__main__':unittest.main()
