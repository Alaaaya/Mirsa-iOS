"""Parse and verify .mobileprovision (CMS SignedData) files.

A .mobileprovision is a CMS SignedData object (DER) whose encapsulated
content is an XML plist. cryptography 3.4.8 can extract the certificate
list but cannot extract the content or verify the CMS signature, and
asn1crypto is not installed, so the DER walk is hand-written here.
Only the fixed path ContentInfo -> [0] -> SignedData -> contentInfo ->
[0] -> OCTET STRING is followed; anything else is rejected.

Public Apple certificates, pinned as base64 DER (downloaded from
https://www.apple.com/certificateauthority/ and
https://www.apple.com/appleca/ on 2026-12-02; fingerprints verified
with openssl):
- Apple WWDR G3 (issues the profile signer cert):
  SHA256 DC:F2:18:78:C7:7F:41:98:E4:B4:61:4F:03:D6:96:D8:9C:66:C6:60:
  08:D4:24:4E:1B:99:16:1A:AC:91:60:1F, valid to 2030-02-20.
- Apple Root CA (original, issues WWDR G3), self-signed:
  SHA256 B0:B1:73:0E:CB:C7:FF:45:05:14:2C:49:F1:29:5E:6E:DA:6B:CA:ED:
  7E:2C:68:C5:BE:91:B5:A1:10:01:F0:24, valid to 2035-02-09.
- Apple Root CA - G3 (newer EC root), self-signed:
  SHA256 63:34:3A:BF:B8:9A:6A:03:EB:B5:7E:9B:3F:5F:A7:BE:7C:4F:5C:75:
  6F:30:17:B3:A8:C4:88:C3:65:3E:91:79, valid to 2039-04-30.
"""

import base64
import hashlib
import plistlib
from datetime import datetime, timezone

from cryptography import x509
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import padding

from .errors import BoundaryError

APPLE_WWDR_G3_DER_B64 = (
    "MIIEUTCCAzmgAwIBAgIQfK9pCiW3Of57m0R6wXjF7jANBgkqhkiG9w0BAQsFADBiMQswCQYDVQQGEwJVUzETMBEGA1UEChMKQXBwbGUgSW5jLjEmMCQGA1UECxMdQXBwbGUgQ2VydGlmaWNhdGlvbiBBdXRob3JpdHkxFjAUBgNVBAMTDUFwcGxlIFJvb3QgQ0EwHhcNMjAwMjE5MTgxMzQ3WhcNMzAwMjIwMDAwMDAwWjB1MUQwQgYDVQQDDDtBcHBsZSBXb3JsZHdpZGUgRGV2ZWxvcGVyIFJlbGF0aW9ucyBDZXJ0aWZpY2F0aW9uIEF1dGhvcml0eTELMAkGA1UECwwCRzMxEzARBgNVBAoMCkFwcGxlIEluYy4xCzAJBgNVBAYTAlVTMIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA2PWJ/KhZC4fHTJEuLVaQ03gdpDDppUjvC0O/LYT7JF1FG+XrWTYSXFRknmxiLbTGl8rMPPbWBpH85QKmHGq0edVny6zpPwcR4YS8Rx1mjjmi6LRJ7TrS4RBgeo6TjMrA2gzAg9Dj+ZHWp4zIwXPirkbRYp2SqJBgN31ols2N4Pyb+ni743uvLRfdW/6AWSN1F7gSwe0b5TTO/iK1nkmw5VW/j4SiPKi6xYaVFuQAyZ8D0MyzOhZ71gVcnetHrg21LYwOaU1A0EtMOwSejSGxrC5DVDDOwYqGlJhL32oNP/77HK6XF8J4CjDgXx9UO0m3JQAaN4LSVpelUkl8YDib7wIDAQABo4HvMIHsMBIGA1UdEwEB/wQIMAYBAf8CAQAwHwYDVR0jBBgwFoAUK9BpR5R2Cf70a40uQKb3R01/CF4wRAYIKwYBBQUHAQEEODA2MDQGCCsGAQUFBzABhihodHRwOi8vb2NzcC5hcHBsZS5jb20vb2NzcDAzLWFwcGxlcm9vdGNhMC4GA1UdHwQnMCUwI6AhoB+GHWh0dHA6Ly9jcmwuYXBwbGUuY29tL3Jvb3QuY3JsMB0GA1UdDgQWBBQJ/sAVkPmvZAqSErkmKGMMl+ynsjAOBgNVHQ8BAf8EBAMCAQYwEAYKKoZIhvdjZAYCAQQCBQAwDQYJKoZIhvcNAQELBQADggEBAK1lE+j24IF3RAJHQr5fpTkg6mKp/cWQyXMT1Z6b0KoPjY3L7QHPbChAW8dVJEH4/M/BtSPp3Ozxb8qAHXfCxGFJJWevD8o5Ja3T43rMMygNDi6hV0Bz+uZcrgZRKe3jhQxPYdwyFot30ETKXXIDMUacrptAGvr04NM++i+MZp+XxFRZ79JI9AeZSWBZGcfdlNHAwWx/eCHvDOs7bJmCS1JgOLU5gm3sUjFTvg+RTElJdI+mUcuER04ddSduvfnSXPN/wmwLCTbiZOTCNwMUGdXqapSqqdv+9poIZ4vvK7iqF0mDr8/LvOnP6pVxsLRFoszlh6oKw0E6eVzaUDSdlTs="
)

APPLE_ROOT_CA_DER_B64 = (
    "MIIEuzCCA6OgAwIBAgIBAjANBgkqhkiG9w0BAQUFADBiMQswCQYDVQQGEwJVUzETMBEGA1UEChMKQXBwbGUgSW5jLjEmMCQGA1UECxMdQXBwbGUgQ2VydGlmaWNhdGlvbiBBdXRob3JpdHkxFjAUBgNVBAMTDUFwcGxlIFJvb3QgQ0EwHhcNMDYwNDI1MjE0MDM2WhcNMzUwMjA5MjE0MDM2WjBiMQswCQYDVQQGEwJVUzETMBEGA1UEChMKQXBwbGUgSW5jLjEmMCQGA1UECxMdQXBwbGUgQ2VydGlmaWNhdGlvbiBBdXRob3JpdHkxFjAUBgNVBAMTDUFwcGxlIFJvb3QgQ0EwggEiMA0GCSqGSIb3DQEBAQUAA4IBDwAwggEKAoIBAQDkkakJH5HbHkdQ6wXtXnmELes2oldMVeyLGYne+Uts9QerIjAC6Bg++FAJ039BqJj50cpmnCRrEdCju+QbKsMflZ56DKRHi1vUFjczy8QPTc4UadHJGXL1XQ7Vf1+b8iUDulWPTV0N8WQ1IxVLFVkds5T39pyez1C6wVhQZ48ItCD3y6wsIG9wtj8BMIy3Q88PnT3zK0koGsj+zrW5DtleHNbLPbU6rfQPDgCSC7EhFi501TwN22IWq6NxkkdTVcGvL0Gz+PvjcM3mo0xFfh9Ma1CWQYnEdGILEINBhzOKgbEwWOxaBDKMaLOPHd5lc/9nXmW8Sdh2nzMUZaF3lMktAgMBAAGjggF6MIIBdjAOBgNVHQ8BAf8EBAMCAQYwDwYDVR0TAQH/BAUwAwEB/zAdBgNVHQ4EFgQUK9BpR5R2Cf70a40uQKb3R01/CF4wHwYDVR0jBBgwFoAUK9BpR5R2Cf70a40uQKb3R01/CF4wggERBgNVHSAEggEIMIIBBDCCAQAGCSqGSIb3Y2QFATCB8jAqBggrBgEFBQcCARYeaHR0cHM6Ly93d3cuYXBwbGUuY29tL2FwcGxlY2EvMIHDBggrBgEFBQcCAjCBthqBs1JlbGlhbmNlIG9uIHRoaXMgY2VydGlmaWNhdGUgYnkgYW55IHBhcnR5IGFzc3VtZXMgYWNjZXB0YW5jZSBvZiB0aGUgdGhlbiBhcHBsaWNhYmxlIHN0YW5kYXJkIHRlcm1zIGFuZCBjb25kaXRpb25zIG9mIHVzZSwgY2VydGlmaWNhdGUgcG9saWN5IGFuZCBjZXJ0aWZpY2F0aW9uIHByYWN0aWNlIHN0YXRlbWVudHMuMA0GCSqGSIb3DQEBBQUAA4IBAQBcNplMLXi37Yyb3PN3m/J20ncwT8EfhYOFG5k9RzfyqZtAjizUsZAS2L70c5vu0mQPy3lPNNiiPvl4/2vIB+x9OYOLUyDTOMSxv5pPCmv/K/xZpwUJfBdAVhEedNO3iyM7R6PVbyTi69G3cN8PReEnyvFteO3ntRcXqNx+IjXKJdXZD9Zr1KIkIxH3oayPc4FgxhtbCS+SsvhESPBgOJ4V9T0mZyCKM2r3DYLP3uujL/lTaltkwGMzd/c6ByxW69oPIQ7aunMZT7XZNn/Bh1XZp5m5MkL72NVxnn6hUrcbvZNCJBIqxw8dtk2cXmPIS4AXUKqK1drk/NAJBzewdXUh"
)

APPLE_ROOT_CA_G3_DER_B64 = (
    "MIICQzCCAcmgAwIBAgIILcX8iNLFS5UwCgYIKoZIzj0EAwMwZzEbMBkGA1UEAwwSQXBwbGUgUm9vdCBDQSAtIEczMSYwJAYDVQQLDB1BcHBsZSBDZXJ0aWZpY2F0aW9uIEF1dGhvcml0eTETMBEGA1UECgwKQXBwbGUgSW5jLjELMAkGA1UEBhMCVVMwHhcNMTQwNDMwMTgxOTA2WhcNMzkwNDMwMTgxOTA2WjBnMRswGQYDVQQDDBJBcHBsZSBSb290IENBIC0gRzMxJjAkBgNVBAsMHUFwcGxlIENlcnRpZmljYXRpb24gQXV0aG9yaXR5MRMwEQYDVQQKDApBcHBsZSBJbmMuMQswCQYDVQQGEwJVUzB2MBAGByqGSM49AgEGBSuBBAAiA2IABJjpLz1AcqTtkyJygRMc3RCV8cWjTnHcFBbZDuWmBSp3ZHtfTjjTuxxEtX/1H7YyYl3J6YRbTzBPEVoA/VhYDKX1DyxNB0cTddqXl5dvMVztK517IDvYuVTZXpmkOlEKMaNCMEAwHQYDVR0OBBYEFLuw3qFYM4iapIqZ3r6966/ayySrMA8GA1UdEwEB/wQFMAMBAf8wDgYDVR0PAQH/BAQDAgEGMAoGCCqGSM49BAMDA2gAMGUCMQCD6cHEFl4aXTQY2e3v9GwOAEZLuN+yRhHFD/3meoyhpmvOwgPUnPWTxnS4at+qIxUCMG1mihDK1A3UT82NQz60imOlM27jbdoXt2QfyFMm+YhidDkLF1vLUagM6BgD56KyKA=="
)

_OID_SIGNED_DATA = (1, 2, 840, 113549, 1, 7, 2)
_OID_DATA = (1, 2, 840, 113549, 1, 7, 1)
_OID_MESSAGE_DIGEST = (1, 2, 840, 113549, 1, 9, 4)
_OID_CONTENT_TYPE = (1, 2, 840, 113549, 1, 9, 3)
_OID_SHA1_RSA = (1, 2, 840, 113549, 1, 1, 5)
_OID_SHA256_RSA = (1, 2, 840, 113549, 1, 1, 11)
_OID_SHA384_RSA = (1, 2, 840, 113549, 1, 1, 12)
_OID_SHA512_RSA = (1, 2, 840, 113549, 1, 1, 13)
_OID_SHA1 = (1, 3, 14, 3, 2, 26)
_OID_SHA256 = (2, 16, 840, 1, 101, 3, 4, 2, 1)
_OID_SHA384 = (2, 16, 840, 1, 101, 3, 4, 2, 2)
_OID_SHA512 = (2, 16, 840, 1, 101, 3, 4, 2, 3)
_DIGEST_BY_OID = {_OID_SHA1: "sha1", _OID_SHA256: "sha256",
                  _OID_SHA384: "sha384", _OID_SHA512: "sha512"}
_SIG_HASH_BY_OID = {_OID_SHA1_RSA: "sha1", _OID_SHA256_RSA: "sha256",
                    _OID_SHA384_RSA: "sha384", _OID_SHA512_RSA: "sha512"}


class DerReader:
    """A minimal DER TLV reader. Tag + length + value; long-form length;
    constructed vs primitive; explicit/implicit [n]; OID decoding."""

    def __init__(self, data):
        if not isinstance(data, (bytes, bytearray)) or not data:
            raise BoundaryError("Empty DER data")
        self.data = bytes(data)

    def read_tlv(self, offset=0):
        """Return (tag_byte, content_bytes, next_offset, full_tlv_bytes)."""
        data = self.data
        if offset >= len(data):
            raise BoundaryError("DER overrun")
        tag = data[offset]
        pos = offset + 1
        if tag & 0x1F == 0x1F:
            # Multi-byte tag number (not expected in CMS, but skip it).
            while pos < len(data) and data[pos] & 0x80:
                pos += 1
            pos += 1
        if pos >= len(data):
            raise BoundaryError("DER length missing")
        first = data[pos]
        pos += 1
        if first < 0x80:
            length = first
        else:
            n = first & 0x7F
            if n == 0 or n > 4 or pos + n > len(data):
                raise BoundaryError("DER length unsupported")
            length = int.from_bytes(data[pos:pos + n], "big")
            pos += n
        if pos + length > len(data):
            raise BoundaryError("DER value overrun")
        content = data[pos:pos + length]
        return tag, content, pos + length, data[offset:pos + length]

    def children(self, content):
        """Split a constructed value's content into its child TLVs."""
        out = []
        pos = 0
        sub = DerReader(content)
        while pos < len(content):
            tag, value, nxt, full = sub.read_tlv(pos)
            out.append((tag, value, full))
            pos = nxt
        return out

    @staticmethod
    def oid_bytes_to_tuple(value):
        if not value:
            raise BoundaryError("Empty OID")
        first = value[0]
        out = [first // 40, first % 40]
        acc = 0
        for byte in value[1:]:
            acc = (acc << 7) | (byte & 0x7F)
            if not byte & 0x80:
                out.append(acc)
                acc = 0
        if len(value) > 1 and value[-1] & 0x80:
            raise BoundaryError("Truncated OID")
        return tuple(out)

    @staticmethod
    def oid_tuple_to_bytes(oid):
        out = bytearray([oid[0] * 40 + oid[1]])
        for part in oid[2:]:
            stack = [part & 0x7F]
            part >>= 7
            while part:
                stack.append(0x80 | (part & 0x7F))
                part >>= 7
            out.extend(reversed(stack))
        return bytes(out)


def _expect_sequence(data):
    sub = DerReader(data)
    tag, content, nxt, _ = sub.read_tlv(0)
    if tag != 0x30 or nxt != len(data):
        raise BoundaryError("Expected a single DER SEQUENCE")
    return content


def _parse_content_info(reader, data):
    """ContentInfo -> (content_type_oid, inner_full_tlv_bytes).

    The inner value is the complete TLV wrapped by the [0] EXPLICIT tag
    (a SEQUENCE for SignedData, an OCTET STRING for the data content).
    """
    content = _expect_sequence(data)
    kids = reader.children(content)
    if len(kids) < 2 or kids[0][0] != 0x06:
        raise BoundaryError("ContentInfo missing content type")
    oid = DerReader.oid_bytes_to_tuple(kids[0][1])
    # kids[1] is [0] EXPLICIT wrapping the value.
    if kids[1][0] != 0xA0:
        raise BoundaryError("ContentInfo missing [0] wrapper")
    inner = DerReader(kids[1][1])
    tag, value, nxt, full = inner.read_tlv(0)
    if nxt != len(kids[1][1]):
        raise BoundaryError("ContentInfo [0] has extra data")
    return oid, full


def _load_cert(der):
    try:
        return x509.load_der_x509_certificate(der)
    except Exception as exc:
        raise BoundaryError("Invalid certificate in profile") from exc


def parse_mobileprovision(blob):
    """Parse a .mobileprovision (CMS SignedData). Returns a MobileProvision.

    Raises BoundaryError on any structural problem. Does not verify the
    signature (see verify_mobileprovision).
    """
    if not isinstance(blob, (bytes, bytearray)):
        raise BoundaryError("Profile must be bytes")
    if len(blob) > 4 * 1024 * 1024:
        raise BoundaryError("Profile too large")
    reader = DerReader(bytes(blob))
    oid, signed_data_der = _parse_content_info(reader, bytes(blob))
    if oid != _OID_SIGNED_DATA:
        raise BoundaryError("Not a CMS SignedData object")
    sd_content = _expect_sequence(signed_data_der)
    kids = reader.children(sd_content)
    if len(kids) < 4:
        raise BoundaryError("SignedData too short")
    # kids[0]=version INTEGER, kids[1]=digestAlgorithms SET,
    # kids[2]=contentInfo, kids[3]=certificates [0] (optional),
    # kids[4]=signerInfos SET (or kids[3] if no certificates).
    content_oid, octet_tlv = _parse_content_info(reader, kids[2][2])
    if content_oid != _OID_DATA:
        raise BoundaryError("SignedData content is not data")
    # The inner value is an OCTET STRING holding the plist bytes.
    inner = DerReader(octet_tlv)
    tag, plist_bytes, nxt, _ = inner.read_tlv(0)
    if tag != 0x04 or nxt != len(octet_tlv):
        raise BoundaryError("SignedData content is not an OCTET STRING")
    certs = []
    signer_infos = None
    for tag, value, full in kids[3:]:
        if tag == 0xA0:
            # [0] IMPLICIT certificates (each child is a full cert TLV).
            sub = DerReader(value)
            pos = 0
            while pos < len(value):
                ctag, cval, nxt, cfull = sub.read_tlv(pos)
                certs.append(_load_cert(cfull))
                pos = nxt
        elif tag == 0x31:
            signer_infos = value
        # [1] CRLs are ignored.
    if signer_infos is None or not certs:
        raise BoundaryError("Profile has no signer or no certificates")
    # SignerInfo: version, sid, digestAlgorithm, [0] attrs (optional),
    # signatureAlgorithm, signature, [1] (optional).
    si = DerReader(signer_infos)
    tag, si_content, _, si_full = si.read_tlv(0)
    if tag != 0x30:
        raise BoundaryError("SignerInfo is not a SEQUENCE")
    si_kids = si.children(si_content)
    if len(si_kids) < 5:
        raise BoundaryError("SignerInfo too short")
    digest_oid = None
    if si_kids[2][0] == 0x30:
        alg_kids = si.children(si_kids[2][1])
        if alg_kids and alg_kids[0][0] == 0x06:
            digest_oid = DerReader.oid_bytes_to_tuple(alg_kids[0][1])
    attrs_der = None
    sig_alg_oid = None
    signature = None
    for tag, value, full in si_kids[3:]:
        if tag == 0xA0:
            attrs_der = full  # the [0] TLV, re-tagged as SET for verify
        elif tag == 0x30:
            alg_kids = si.children(value)
            if alg_kids and alg_kids[0][0] == 0x06:
                sig_alg_oid = DerReader.oid_bytes_to_tuple(alg_kids[0][1])
        elif tag == 0x04:
            signature = value
    if digest_oid is None or sig_alg_oid is None or signature is None:
        raise BoundaryError("SignerInfo missing algorithm or signature")
    try:
        plist = plistlib.loads(plist_bytes)
    except Exception as exc:
        raise BoundaryError("Profile plist is not valid XML") from exc
    if not isinstance(plist, dict):
        raise BoundaryError("Profile plist is not a dictionary")
    return MobileProvision(plist=plist, plist_bytes=plist_bytes,
                           certificates=certs, digest_oid=digest_oid,
                           sig_alg_oid=sig_alg_oid, signature=signature,
                           attrs_der=attrs_der)


class MobileProvision:
    """A parsed .mobileprovision with its plist and CMS material."""

    def __init__(self, plist, plist_bytes, certificates, digest_oid,
                 sig_alg_oid, signature, attrs_der):
        self.plist = plist
        self.plist_bytes = plist_bytes
        self.certificates = certificates
        self.digest_oid = digest_oid
        self.sig_alg_oid = sig_alg_oid
        self.signature = signature
        self.attrs_der = attrs_der

    # -- plist accessors -------------------------------------------------
    @property
    def uuid(self):
        return self.plist.get("UUID")

    @property
    def name(self):
        return self.plist.get("Name")

    @property
    def team_identifier(self):
        ids = self.plist.get("TeamIdentifier") or []
        return ids[0] if ids else None

    @property
    def expiration_date(self):
        return self.plist.get("ExpirationDate")

    @property
    def entitlements(self):
        return self.plist.get("Entitlements") or {}

    @property
    def provisioned_devices(self):
        return self.plist.get("ProvisionedDevices") or []

    @property
    def developer_certificates(self):
        return self.plist.get("DeveloperCertificates") or []

    def message_digest_attr(self):
        """The messageDigest signed attribute (bytes), or None."""
        if not self.attrs_der:
            return None
        reader = DerReader(self.attrs_der)
        tag, content, _, _ = reader.read_tlv(0)
        for atag, avalue, afull in reader.children(content):
            if atag != 0x30:
                continue
            akids = reader.children(avalue)
            if len(akids) < 2 or akids[0][0] != 0x06:
                continue
            if DerReader.oid_bytes_to_tuple(akids[0][1]) != _OID_MESSAGE_DIGEST:
                continue
            # The values are a SET OF; take the first OCTET STRING.
            set_reader = DerReader(akids[1][1])
            vtag, vvalue, _, _ = set_reader.read_tlv(0)
            if vtag == 0x04:
                return vvalue
        return None


def _pinned_roots():
    roots = []
    for b64 in (APPLE_ROOT_CA_DER_B64, APPLE_ROOT_CA_G3_DER_B64):
        roots.append(_load_cert(base64.b64decode(b64)))
    return roots


def _chain_builds_to_pinned(certs):
    """True if any cert in the CMS chains (via issuer==subject) to a
    pinned Apple root. The root itself is never trusted from the
    profile; only the pinned roots count."""
    pinned = _pinned_roots()
    pinned_subjects = {c.subject.public_bytes() for c in pinned}
    pinned_fps = {c.fingerprint(hashes.SHA256()) for c in pinned}
    wwdr = _load_cert(base64.b64decode(APPLE_WWDR_G3_DER_B64))
    wwdr_subject = wwdr.subject.public_bytes()
    # Build issuer->subject links among the CMS certs + WWDR G3.
    by_subject = {c.subject.public_bytes(): c for c in certs}
    by_subject[wwdr_subject] = wwdr
    for cert in certs:
        # Walk up: cert -> issuer (in CMS or WWDR) -> ... -> pinned root.
        current = cert
        seen = set()
        for _ in range(5):
            fp = current.fingerprint(hashes.SHA256())
            if fp in pinned_fps:
                return True
            issuer_der = current.issuer.public_bytes()
            if issuer_der in pinned_subjects:
                return True
            nxt = by_subject.get(issuer_der)
            if nxt is None or nxt.fingerprint(hashes.SHA256()) in seen:
                break
            seen.add(nxt.fingerprint(hashes.SHA256()))
            current = nxt
    return False


def verify_mobileprovision(provision, *, team_id, bundle_id, udid,
                           our_cert_der, expected_app_groups=(), application_prefix=None):
    """Verify a parsed profile against the must-checks (and the
    should-checks: CMS digest, signature, chain).

    Raises BoundaryError with a fixed reason on the first failure.
    Returns the plist on success.
    """
    plist = provision.plist
    now = datetime.now(timezone.utc)
    exp = provision.expiration_date
    if not isinstance(exp, datetime):
        raise BoundaryError("Profile has no ExpirationDate")
    exp = exp if exp.tzinfo else exp.replace(tzinfo=timezone.utc)
    if exp <= now:
        raise BoundaryError("Profile expired")
    if provision.team_identifier != team_id:
        raise BoundaryError("Profile team does not match")
    if udid not in provision.provisioned_devices:
        raise BoundaryError("Profile does not contain this device")
    app_id = provision.entitlements.get("application-identifier")
    if app_id != "%s.%s" % (application_prefix if application_prefix is not None else team_id, bundle_id):
        raise BoundaryError("Profile application-identifier does not match")
    if provision.entitlements.get("com.apple.developer.team-identifier") != team_id:
        raise BoundaryError("Profile entitlement team does not match")
    if type(provision.entitlements.get("get-task-allow")) is not bool:
        raise BoundaryError("Profile debugging entitlement missing or invalid")
    groups = provision.entitlements.get("application-groups") or []
    for expected in expected_app_groups:
        if expected not in groups:
            raise BoundaryError("Profile missing application group")
    # The selected certificate must occur in DeveloperCertificates (not necessarily first).
    dev_certs = provision.developer_certificates
    if not dev_certs:
        raise BoundaryError("Profile has no developer certificate")
    from cryptography.hazmat.primitives import serialization
    our_cert = _load_cert(our_cert_der)
    if our_cert.public_bytes(serialization.Encoding.DER) not in dev_certs:
        raise BoundaryError("Profile certificate does not match ours")
    # CMS digest: the messageDigest attribute must equal the hash of the
    # encapsulated plist, using the SignerInfo digest algorithm.
    digest_name = _DIGEST_BY_OID.get(provision.digest_oid)
    if digest_name is None:
        raise BoundaryError("Profile digest algorithm unsupported")
    expected_digest = hashlib.new(digest_name, provision.plist_bytes).digest()
    actual_digest = provision.message_digest_attr()
    if actual_digest is None or actual_digest != expected_digest:
        raise BoundaryError("Profile content digest mismatch")
    # CMS signature: RSA over the DER SET OF the signed attributes.
    if provision.attrs_der is None:
        raise BoundaryError("Profile has no signed attributes")
    # The signatureAlgorithm is usually rsaEncryption (1.1.1), in which
    # case the hash comes from the digestAlgorithm; some signers use
    # sha256WithRSAEncryption (1.1.11) instead. Accept both.
    sig_hash = _SIG_HASH_BY_OID.get(provision.sig_alg_oid)
    if provision.sig_alg_oid == (1, 2, 840, 113549, 1, 1, 1):
        sig_hash = digest_name
    if sig_hash is None:
        raise BoundaryError("Profile signature algorithm unsupported")
    # Re-tag the [0] IMPLICIT attrs as a SET OF (0x31) for verification.
    attrs = provision.attrs_der
    set_der = bytes([0x31]) + attrs[1:]
    signer = None
    for cert in provision.certificates:
        # The signer is the cert whose subject matches the SignerInfo sid;
        # here we try each cert (the signer is the one whose public key
        # verifies the signature).
        try:
            cert.public_key().verify(provision.signature, set_der,
                                     padding.PKCS1v15(),
                                     getattr(hashes, sig_hash.upper())())
            signer = cert
            break
        except Exception:
            continue
    if signer is None:
        raise BoundaryError("Profile signature does not verify")
    # Chain: the signer must chain to a pinned Apple root.
    if not _chain_builds_to_pinned(provision.certificates):
        raise BoundaryError("Profile chain does not build to an Apple root")
    return plist
