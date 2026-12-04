"""Tests written without producer source or expected-output consultation."""
import json
import pathlib
import unittest
from codec import *

class Offline(unittest.TestCase):
    def setUp(self):
        self.x = [DOMAIN+b'install-bootstrap',u(4)] + [bytes([n])*32 for n in range(1,8)] + [b'com.alaa.mirsa',b'TEAM123',u(100),u(600)]
        self.b = Bootstrap.decode(f(*self.x))
        self.r = [DOMAIN+b'request',u(4),b'R'*32,u(1),self.b.challenge,b'K'*32,u(101),u(590),self.x[6],self.x[5]]
        self.raw = f(*self.r)
        self.outer = f(DOMAIN+b'install-bootstrap-response',u(4),self.b.digest,self.raw)

    def test_round_trip(self):
        self.assertEqual(self.b.fields,tuple(self.x))
        self.assertEqual(response(self.outer,self.b,self.raw),tuple(self.r))
        self.b.compare_public_context(self.x)

    def test_every_prefix(self):
        for data,decode in [(self.b.raw,Bootstrap.decode),(self.raw,request),(self.outer,lambda v:response(v,self.b,self.raw))]:
            for n in range(len(data)):
                with self.subTest(length=n),self.assertRaises(ValueError): decode(data[:n])

    def test_extra_overlong_headers(self):
        for bad in [self.b.raw+b'x', self.b.raw+f(b''), b'\xff'*4+self.b.raw, b'x'*4097]:
            with self.assertRaises(ValueError): Bootstrap.decode(bad)

    def test_every_bootstrap_field_bound_to_context(self):
        for i in range(13):
            x=list(self.x); x[i] = x[i][:-1] + bytes([x[i][-1]^1])
            with self.subTest(i=i),self.assertRaises(ValueError):
                Bootstrap.decode(f(*x)).compare_public_context(self.x)

    def test_integer_and_digest_width_zero(self):
        for i in range(1,13):
            if i in (9,10): continue
            for value in [b'',self.x[i][:-1],self.x[i]+b'0'] + ([bytes(len(self.x[i]))] if i != 11 else []):
                x=list(self.x);x[i]=value
                with self.subTest(i=i,value=value),self.assertRaises(ValueError): Bootstrap.decode(f(*x))

    def test_bundle_team_grammar(self):
        for i in (9,10):
            invalid=[b'',b'x'* (256 if i==9 else 33),b'a_b',b' a',b'a/b',b'\xff',b'\x00']
            invalid += [b'.a',b'a.',b'a..b'] if i==9 else [b'a.b',b'a-b']
            for v in invalid:
                x=list(self.x);x[i]=v
                with self.subTest(i=i,v=v),self.assertRaises(ValueError): Bootstrap.decode(f(*x))

    def test_lifetime(self):
        for a,b in [(1,1),(2,1),(1,602),(MAX_U64-599,MAX_U64)]:
            x=list(self.x);x[11:]=[u(a),u(b)]
            with self.assertRaises(ValueError): Bootstrap.decode(f(*x))
        for now in [0,69,600,MAX_U64]:
            with self.assertRaises(ValueError): wall(100,600,now)
        wall(100,600,70);wall(100,600,599)

    def test_response_fields_and_retained_key(self):
        for i in range(4):
            outer=list(parse(self.outer,4,8192));outer[i]+=b'x'
            with self.assertRaises(ValueError): response(f(*outer),self.b,self.raw)
        for i in range(10):
            r=list(self.r);r[i]=r[i][:-1]+bytes([r[i][-1]^1])
            with self.subTest(i=i),self.assertRaises(ValueError):
                response(f(DOMAIN+b'install-bootstrap-response',u(4),self.b.digest,f(*r)),self.b,self.raw)

    def test_request_context_even_when_retained(self):
        for i in (4,8,9):
            r=list(self.r);r[i]=b'Z'*32;raw=f(*r)
            with self.assertRaises(ValueError): response(f(DOMAIN+b'install-bootstrap-response',u(4),self.b.digest,raw),self.b,raw)
        for a,b in [(99,590),(101,601)]:
            r=list(self.r);r[6:8]=[u(a),u(b)];raw=f(*r)
            with self.assertRaises(ValueError): response(f(DOMAIN+b'install-bootstrap-response',u(4),self.b.digest,raw),self.b,raw)

    def test_session_is_label_only(self):
        label=session_label(b'a'*32,b'b'*32,b'c'*32)
        self.assertNotEqual(label,session_label(b'a'*32,b'd'*32,b'c'*32))
        with self.assertRaises(ValueError):session_label(bytes(32),b'b'*32,b'c'*32)

    def test_expired_request_inside_live_bootstrap(self):
        x=list(self.x);x[12]=u(500);b=Bootstrap.decode(f(*x))
        r=list(self.r);r[4]=b.challenge;r[7]=u(490)
        raw=f(*r);outer=f(DOMAIN+b'install-bootstrap-response',u(4),b.digest,raw)
        # Structural parse accepts; bootstrap wall check alone ALSO accepts.
        response(outer,b,raw)
        wall(b.created,b.expires,490)
        with self.assertRaises(ValueError):
            validate_offline_response(b.raw,outer,raw,x,utc_now=490)
        validate_offline_response(b.raw,outer,raw,x,utc_now=489)

    def test_composition_checks_both_lifetimes_and_exact_context(self):
        validate_offline_response(self.b.raw,self.outer,self.raw,self.x,utc_now=101)
        for now in (0,590,600):
            with self.assertRaises(ValueError):
                validate_offline_response(self.b.raw,self.outer,self.raw,self.x,utc_now=now)
        wrong=list(self.x);wrong[8]=b'Z'*32
        with self.assertRaises(ValueError):
            validate_offline_response(self.b.raw,self.outer,self.raw,wrong,utc_now=101)

if __name__=='__main__':unittest.main()
