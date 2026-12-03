"""Independent gzip fixtures and full production main regression. Offline only."""
import base64
import gzip
import hashlib
import json
from pathlib import Path
import plistlib
import unittest
from unittest.mock import patch
from mirsa_ashell import devsession, net
from mirsa_ashell.errors import BoundaryError
import test_provisioning_flow as portal

VECTORS=json.loads(Path(__file__).with_name('test_compression_vectors.json').read_text())
LIMIT=4*1024*1024

def raw(name):
    item=VECTORS['cases'][name]
    b=base64.b64decode(item['base64'],validate=True)
    assert hashlib.sha256(b).hexdigest()==item['sha256']
    return b

def response(blob,encoding='gzip'):
    b=net.ResponseBytes(blob);b.content_encoding=encoding;b.http_status=200
    return b

class DeveloperCompression(unittest.TestCase):
    def test_system_gzip_fixtures_and_byte_first_binary_xml_json(self):
        for name in VECTORS['cases']:
            with self.subTest(shape=name):
                b=raw(name)
                self.assertEqual(devsession.decode_response(response(b,'gzip' if name.startswith('gzip-') else '')),VECTORS['expected'])

    def test_gzip_magic_without_header_and_case_insensitive_header(self):
        for encoding in ('','identity','GZip',' gzip ','x-gzip'):
            self.assertEqual(devsession.decode_response(response(raw('gzip-binary'),encoding)),VECTORS['expected'])

    def test_already_decompressed_response_is_not_decompressed_again(self):
        for name in ('xml','binary','json','headerless-dict'):
            self.assertEqual(devsession.decode_response(response(raw(name))),VECTORS['expected'])

    def test_original_binary_bytes_are_not_text_decoded_or_xml_scanned(self):
        value={'resultCode':0,'payload':b'\xff\xfe<!ENTITY not-xml>'}
        b=plistlib.dumps(value,fmt=plistlib.FMT_BINARY)
        self.assertEqual(devsession.decode_response(b),value)
        self.assertEqual(devsession.decode_response(response(gzip.compress(b))),value)

    def test_unknown_stacked_duplicate_and_non_text_encodings_fail_closed(self):
        for encoding in ('br','deflate','gzip, br','gzip,gzip','identity,gzip','zstd','g'*129,None,1,b'gzip'):
            with self.subTest(encoding=encoding):
                with self.assertRaises(BoundaryError):
                    devsession.decode_response(response(raw('xml'),encoding))

    def test_gzip_bomb_bounded_before_parsing_and_compressed_limit(self):
        bomb=gzip.compress(b'x'*(LIMIT+1),mtime=0)
        with patch.object(devsession.json,'loads',side_effect=AssertionError('must not parse oversize')):
            with self.assertRaises(BoundaryError):devsession.decode_response(response(bomb))
        with self.assertRaises(BoundaryError):devsession.decode_response(response(b'x'*(LIMIT+1)))

    def test_decompressed_exact_limit_is_accepted(self):
        prefix=b'{"resultCode":0,"padding":"';suffix=b'"}'
        b=prefix+b'x'*(LIMIT-len(prefix)-len(suffix))+suffix
        self.assertEqual(len(b),LIMIT)
        value=devsession.decode_response(response(gzip.compress(b,mtime=0)))
        self.assertEqual(value['resultCode'],0)
        self.assertEqual(len(value['padding']),LIMIT-len(prefix)-len(suffix))

    def test_truncation_crc_corruption_bad_header_trailing_nested_concat_rejected(self):
        b=raw('gzip-xml');crc=bytearray(b);crc[-8]^=1;isize=bytearray(b);isize[-1]^=1
        cases=[b[:i] for i in (2,5,10,len(b)-8,len(b)-1)]
        cases += [bytes(crc),bytes(isize),b'\x1f\x8bBAD',b+b'junk',b+b,gzip.compress(b),gzip.compress(b'')]
        for blob in cases:
            with self.subTest(size=len(blob)):
                with self.assertRaises(BoundaryError):devsession.decode_response(response(blob))

    def test_malformed_decompressed_payloads_still_rejected(self):
        for b in (b'\xff',b'<dict>',b'[]',b'null',b'{"resultCode":NaN}',
                  b'<!DOCTYPE plist [<!ENTITY x "PRIVATE">]><plist><dict/></plist>'):
            with self.assertRaises(Exception):devsession.decode_response(response(gzip.compress(b)))

    def test_full_main_previous_fallthrough_reproduces_unicode_error_then_fixed_main_passes(self):
        # wifi09 decoder only recognized XML/bplist wire prefixes, then called
        # json.loads(original bytes). gzip bytes take exactly that old branch.
        # This does NOT assert that the unseen phone body was actually gzip.
        with patch.object(devsession,'decode_response',side_effect=json.loads):
            error,requests,_,validated=portal.ProvisionFlow().flow('gzip-xml')
        self.assertIsInstance(error,UnicodeDecodeError)
        summary=net.error_summary(error)
        self.assertIn('substage=developer-response-parse',summary)
        self.assertIn('operation=developer-list-teams',summary)
        self.assertIn('local_class=UnicodeDecodeError HTTP=200',summary)
        self.assertEqual(validated,[])
        self.assertEqual(len([r for r in requests if 'listTeams.action' in r.full_url]),1)
        error,_,_,validated=portal.ProvisionFlow().flow('gzip-xml')
        self.assertIsInstance(error,portal.StopAfterProvisioning)
        self.assertEqual(len(validated),1)

    def test_full_main_all_compressed_portal_encodings_through_real_provisioning(self):
        for shape in ('gzip-xml','gzip-binary','gzip-headerless-dict','gzip-json'):
            with self.subTest(shape=shape):
                error,requests,prompts,validated=portal.ProvisionFlow().flow(shape)
                self.assertIsInstance(error,portal.StopAfterProvisioning)
                self.assertEqual(len(validated),1);self.assertEqual(len(prompts),2)
                self.assertEqual(len([r for r in requests if 'submitDevelopmentCSR.action' in r.full_url]),1)

    def test_full_main_missing_header_and_stale_header_do_not_double_decode(self):
        for shape,header in (('gzip-binary',''),('xml','gzip'),('binary','gzip'),('json','gzip')):
            error,_,_,validated=portal.ProvisionFlow().flow(shape,content_encoding=header)
            self.assertIsInstance(error,portal.StopAfterProvisioning);self.assertEqual(len(validated),1)

    def test_full_main_malformed_compression_and_unsupported_encoding_no_retry(self):
        for blob,header in ((raw('gzip-xml')[:-1],'gzip'),(gzip.compress(b'x'*(LIMIT+1)),'gzip'),(raw('xml'),'br')):
            error,requests,_,validated=portal.ProvisionFlow().flow(failure=('listTeams',blob),content_encoding=header)
            self.assertIsInstance(error,BoundaryError);self.assertEqual(validated,[])
            text=net.error_summary(error)
            self.assertIn('substage=developer-response-parse',text)
            self.assertIn('operation=developer-list-teams',text);self.assertIn('HTTP=200',text)
            self.assertEqual(len([r for r in requests if 'listTeams.action' in r.full_url]),1)
            self.assertNotIn('PRIVATE',text)

    def test_full_main_gzip_developer_rejections_retain_numeric_error(self):
        error,requests,_,validated=portal.ProvisionFlow().flow('gzip-xml',failure=('listTeams',portal.PORTAL['errors'][0]))
        self.assertIsInstance(error,devsession.DeveloperError)
        self.assertIn('developer_code=7460',net.error_summary(error))
        self.assertIn('HTTP=200',net.error_summary(error));self.assertEqual(validated,[])

    def test_transport_preserves_duplicate_header_metadata_and_original_bytes(self):
        from email.message import Message
        class Reply:
            status=200
            headers=Message()
            headers['Content-Encoding']='gzip'
            headers['Content-Encoding']='gzip'
            def read(self,n):return raw('gzip-xml')[:n]
            def __enter__(self):return self
            def __exit__(self,*a):pass
        class Opener:
            def open(self,*a,**k):return Reply()
        with patch.object(net,'tls_context',return_value=None),patch.object(net,'build_opener',return_value=Opener()):
            b=net.request('https://developerservices2.apple.com/services/QH65B2/listTeams.action',hosts=net.DEV_HOSTS)
        self.assertEqual(b,raw('gzip-xml'));self.assertEqual(b.http_status,200)
        self.assertEqual(b.content_encoding,'gzip,gzip')
        with self.assertRaises(BoundaryError):devsession.decode_response(b)

if __name__=='__main__':unittest.main()
