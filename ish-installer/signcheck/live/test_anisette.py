"""Offline v3 transcript tests. No credentials, Apple calls or device access."""
import base64
import hashlib
import json
import unittest
from unittest.mock import patch
import run
from mirsa_ashell import anisette as a
from urllib.error import HTTPError
from mirsa_ashell.net import error_summary, diagnostic_stage

class Memory:
    def __init__(self): self.values = {}
    def read(self, k): return self.values.get(k)
    def write(self, k, v): self.values[k] = v

class Socket:
    def __init__(self, messages):
        self.messages = iter(messages); self.sent = []; self.closed = False
    def connect(self, url): return self
    def recv_text(self): return json.dumps(next(self.messages))
    def send_text(self, text): self.sent.append(json.loads(text))
    def close(self): self.closed = True

class GS:
    def __init__(self, error=None): self.calls = []; self.error = error
    def get_url(self, key): return key
    def plist_request(self, url, body, extra_headers=None):
        self.calls.append((url, body, extra_headers))
        if url == 'midFinishProvisioning' and self.error: raise self.error
        return {'Response': {'spim':'synthetic-spim'} if url == 'midStartProvisioning' else {'ptm':'synthetic-ptm','tk':'synthetic-tk'}}

TRANSCRIPT = [{'result':'GiveIdentifier'}, {'result':'GiveStartProvisioningData'},
              {'result':'GiveEndProvisioningData','cpim':'synthetic-cpim'},
              {'result':'ProvisioningSuccess','adi_pb':base64.b64encode(b'synthetic-adi').decode()}]
HEADERS = {'X-Apple-I-MD':'synthetic-md', 'X-Apple-I-MD-M':'synthetic-mdm', 'X-Apple-I-MD-RINFO':'17106176',
           'X-Mme-Device-Id':'wrong-shared-id','X-Apple-I-MD-LU':'wrong-shared-lu'}

class Tests(unittest.TestCase):
    def provider(self):
        p = a.RemoteV3AnisetteProvider('https://example.org', Memory())
        p._state = a.AnisetteState(bytes(range(16)))
        return p
    def test_full_transcript_and_identity(self):
        p=self.provider(); ws=Socket(TRANSCRIPT); gs=GS()
        with patch('mirsa_ashell.websocket.WebSocketClient',return_value=ws), patch.object(a,'request',return_value=json.dumps(HEADERS).encode()):
            data=p.provision(gs)
        self.assertEqual([c[0] for c in gs.calls], ['midStartProvisioning','midFinishProvisioning'])
        self.assertEqual(ws.sent, [{'identifier':base64.b64encode(bytes(range(16))).decode()}, {'spim':'synthetic-spim'}, {'ptm':'synthetic-ptm','tk':'synthetic-tk'}])
        self.assertEqual(gs.calls[1][1], {'Header':{},'Request':{'cpim':'synthetic-cpim'}})
        headers=data.get_headers()
        for _,_,h in gs.calls:
            self.assertEqual(h['X-Mme-Device-Id'],'00010203-0405-0607-0809-0a0b0c0d0e0f')
            self.assertEqual(h['X-Apple-I-MD-LU'],hashlib.sha256(bytes(range(16))).hexdigest())
            self.assertEqual(h['X-Mme-Device-Id'],headers['X-Mme-Device-Id'])
            self.assertEqual(h['X-Apple-I-MD-LU'],headers['X-Apple-I-MD-LU'])
            self.assertEqual(h['X-Apple-I-TimeZone'],'UTC')
            self.assertEqual(h['X-Apple-Locale'],'en_US')
            self.assertRegex(h['X-Apple-I-Client-Time'],r'^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$')
        self.assertTrue(ws.closed)
        self.assertTrue(p.storage.values)
        self.assertEqual(p.state.adi_pb,b'synthetic-adi')
    def test_out_of_order_no_apple_no_persist(self):
        for message in [TRANSCRIPT[1], TRANSCRIPT[2], TRANSCRIPT[3]]:
            p=self.provider(); gs=GS(); ws=Socket([message])
            with patch('mirsa_ashell.websocket.WebSocketClient',return_value=ws), self.assertRaisesRegex(a.BoundaryError,'out of order'):
                p.provision(gs)
            self.assertFalse(gs.calls); self.assertFalse(p.storage.values); self.assertTrue(ws.closed)
    def test_duplicate_start_never_retries(self):
        p=self.provider(); gs=GS(); ws=Socket(TRANSCRIPT[:2]+[TRANSCRIPT[1]])
        with patch('mirsa_ashell.websocket.WebSocketClient',return_value=ws), self.assertRaisesRegex(a.BoundaryError,'out of order'):
            p.provision(gs)
        self.assertEqual(len(gs.calls),1); self.assertFalse(p.storage.values)
    def test_http401_propagates_without_retry_or_state(self):
        p=self.provider(); error=HTTPError('https://gsa.apple.com/grandslam/MidService/finishMachineProvisioning',401,'private-response',{},None); gs=GS(error); ws=Socket(TRANSCRIPT)
        with patch('mirsa_ashell.websocket.WebSocketClient',return_value=ws), diagnostic_stage("anisette-provisioning"), self.assertRaises(HTTPError) as ctx:
            p.provision(gs)
        self.assertIs(ctx.exception,error); self.assertEqual(len(gs.calls),2)
        self.assertIn("HTTP=401",error_summary(error))
        self.assertNotIn("private-response",error_summary(error))
        self.assertFalse(p.storage.values); self.assertIsNone(p.state.adi_pb); self.assertTrue(ws.closed)
    def test_mac_selected_not_first_android(self):
        self.assertEqual(run.select_anisette_server([{'url':'https://android.example','kind':0},{'url':'https://mac.example','kind':2}]),'https://mac.example')
    def test_no_mac_stops_not_fallback(self):
        with self.assertRaises(run.BoundaryError):run.select_anisette_server([{'url':'https://android.example','kind':0}])
    def test_provider_namespaces_differ(self):
        self.assertNotEqual(hashlib.sha256(b'https://old.example').hexdigest(),hashlib.sha256(b'https://mac.example').hexdigest())
    def test_existing_success_state_reused(self):
        p=self.provider(); p.state.adi_pb=b'synthetic'; p._save_state()
        p2=a.RemoteV3AnisetteProvider(p.url,p.storage)
        self.assertEqual(p2.state.keychain_identifier,p.state.keychain_identifier)
        self.assertEqual(p2.state.adi_pb,p.state.adi_pb)

if __name__=='__main__': unittest.main()
