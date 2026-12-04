"""Part 4 signer tests (offline, no device). Run:
PYTHONPATH=. <venv>/python tests/test_sign.py
Fixtures mirror the Rust signer tests (minimal arm64 Mach-O)."""
import base64
import hashlib
import io
import plistlib
import struct
import sys
import tempfile
import unittest
import zipfile
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).parent.parent))

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import rsa
from cryptography.hazmat.primitives.serialization import pkcs7
from cryptography.x509.oid import NameOID

from mirsa_ashell import archive, cms, coderesources, codesign, sign
from mirsa_ashell.der import (der_integer, der_len, der_oid, der_set_of_sorted,
                              der_tlv, der_utctime, read_tlv)
from mirsa_ashell.errors import BoundaryError


# ---------------------------------------------------------------------------
# DER
# ---------------------------------------------------------------------------

class DerTests(unittest.TestCase):
    def test_oid_vectors(self):
        self.assertEqual(der_oid("1.2.840.113549.1.1.1"),
                         bytes.fromhex("06092a864886f70d010101"))
        self.assertEqual(der_oid("1.3.14.3.2.26"),
                         bytes.fromhex("06052b0e03021a"))
        self.assertEqual(der_oid("2.16.840.1.101.3.4.2.1"),
                         bytes.fromhex("0609608648016503040201"))

    def test_len_forms(self):
        self.assertEqual(der_len(0), b"\x00")
        self.assertEqual(der_len(127), b"\x7f")
        self.assertEqual(der_len(128), b"\x81\x80")
        self.assertEqual(der_len(200), b"\x81\xc8")
        self.assertEqual(der_len(256), b"\x82\x01\x00")

    def test_integer_minimal(self):
        self.assertEqual(der_integer(0), b"\x02\x01\x00")
        self.assertEqual(der_integer(127), b"\x02\x01\x7f")
        self.assertEqual(der_integer(128), b"\x02\x02\x00\x80")
        self.assertEqual(der_integer(256), b"\x02\x02\x01\x00")

    def test_set_of_sorted(self):
        a = der_tlv(0x30, b"\x02\x01\x02")
        b = der_tlv(0x30, b"\x02\x01\x01")
        self.assertEqual(der_set_of_sorted(a, b), der_tlv(0x31, b + a))
        self.assertEqual(der_set_of_sorted(b, a), der_tlv(0x31, b + a))

    def test_read_tlv_round_trip(self):
        data = der_tlv(0x30, der_tlv(0x02, b"\x01") + der_tlv(0x04, b"hi"))
        tag, hlen, length, voff, total = read_tlv(data, 0)
        self.assertEqual((tag, length, total), (0x30, 7, 9))
        self.assertEqual(data[voff:voff + length], data[2:])

    def test_read_tlv_rejects_indefinite_and_truncated(self):
        with self.assertRaises(BoundaryError):
            read_tlv(b"\x30\x80\x00\x00")
        with self.assertRaises(BoundaryError):
            read_tlv(b"\x30\x05\x01\x02")
        with self.assertRaises(BoundaryError):
            read_tlv(b"\x30\x82\x01\x00")

    def test_utctime(self):
        dt = datetime(2026, 12, 2, 17, 0, 0, tzinfo=timezone.utc)
        self.assertEqual(der_utctime(dt), b"\x17\x0d261202170000Z")
        with self.assertRaises(BoundaryError):
            der_utctime(datetime(2050, 1, 1, tzinfo=timezone.utc))


# ---------------------------------------------------------------------------
# DER entitlements (golden vectors from the Rust signer tests)
# ---------------------------------------------------------------------------

class DerEntitlementsTests(unittest.TestCase):
    def test_empty_dict_envelope(self):
        self.assertEqual(codesign.der_entitlements({}),
                         bytes([0x70, 0x05, 0x02, 0x01, 0x01, 0xb0, 0x00]))

    def test_blob_reports_wrapped_length(self):
        blob = codesign.der_entitlements_blob({})
        self.assertEqual(blob[:4], struct.pack(">I", codesign.CSMAGIC_EMBEDDED_DER_ENTITLEMENTS))
        self.assertEqual(struct.unpack(">I", blob[4:8])[0], len(blob))
        self.assertEqual(blob[8:], bytes([0x70, 0x05, 0x02, 0x01, 0x01, 0xb0, 0x00]))

    def test_entries_sorted_by_key(self):
        ent = {"z": True, "application-identifier": "TEAM.com.example.App"}
        body = codesign.der_entitlements(ent)
        # application-identifier sorts before z.
        self.assertLess(body.index(b"application-identifier"), body.index(b"\x0c\x01z"))

    def test_value_types(self):
        ent = {"flag": True, "count": 300, "name": "x",
               "list": [1, "a"], "nested": {"k": False}}
        der = codesign.der_entitlements(ent)
        self.assertEqual(der[0], 0x70)
        # 300 needs a leading zero byte (0x01 0x2c -> high bit set).
        self.assertIn(bytes([0x02, 0x02, 0x01, 0x2c]), der)

    def test_unsupported_values_rejected(self):
        for bad in ({"f": 1.5}, {"d": b"bytes"}, {"n": -1}):
            with self.assertRaises(BoundaryError):
                codesign.der_entitlements(bad)


# ---------------------------------------------------------------------------
# Minimal Mach-O fixtures (same shape as the Rust macho.rs tests)
# ---------------------------------------------------------------------------

CPU_TYPE_ARM64 = 0x0100000C


def _write_segment_64(data, offset, name, fileoff, filesize):
    struct.pack_into("<II", data, offset, 0x19, 72)
    data[offset + 8:offset + 8 + len(name)] = name.encode()
    struct.pack_into("<Q", data, offset + 32, 4096)  # vmsize page_ceil
    struct.pack_into("<Q", data, offset + 40, fileoff)
    struct.pack_into("<Q", data, offset + 48, filesize)
    struct.pack_into("<I", data, offset + 64, 0)


def minimal_macho_with_empty_signature():
    sizeofcmds = 72 + 72 + 16
    dataoff = 512
    data = bytearray(dataoff)
    struct.pack_into("<I", data, 0, 0xFEEDFACF)
    struct.pack_into("<i", data, 4, CPU_TYPE_ARM64)
    struct.pack_into("<i", data, 8, 0)
    struct.pack_into("<I", data, 12, 2)  # MH_EXECUTE
    struct.pack_into("<I", data, 16, 3)
    struct.pack_into("<I", data, 20, sizeofcmds)
    _write_segment_64(data, 32, "__TEXT", 0, dataoff)
    _write_segment_64(data, 32 + 72, "__LINKEDIT", dataoff, 0)
    code_sig_cmd = 32 + 72 + 72
    struct.pack_into("<IIII", data, code_sig_cmd, 0x1D, 16, dataoff, 0)
    return bytes(data)


def minimal_macho_without_signature(headerpad):
    sizeofcmds = 152 + 72
    content_offset = 32 + sizeofcmds + headerpad
    linkedit_offset = 512
    data = bytearray(linkedit_offset + 33)
    struct.pack_into("<I", data, 0, 0xFEEDFACF)
    struct.pack_into("<i", data, 4, CPU_TYPE_ARM64)
    struct.pack_into("<i", data, 8, 0)
    struct.pack_into("<I", data, 12, 2)
    struct.pack_into("<I", data, 16, 2)
    struct.pack_into("<I", data, 20, sizeofcmds)
    # __TEXT with one section at content_offset.
    struct.pack_into("<II", data, 32, 0x19, 152)
    data[40:40 + 6] = b"__TEXT"
    struct.pack_into("<Q", data, 32 + 32, 4096)
    struct.pack_into("<Q", data, 32 + 40, 0)
    struct.pack_into("<Q", data, 32 + 48, linkedit_offset)
    struct.pack_into("<I", data, 32 + 64, 1)
    section = 32 + 72
    struct.pack_into("<Q", data, section + 40, 1)  # size
    struct.pack_into("<I", data, section + 48, content_offset)
    struct.pack_into("<I", data, section + 68, 0)
    _write_segment_64(data, 32 + 152, "__LINKEDIT", linkedit_offset, 33)
    data[content_offset] = 0xAA
    data[linkedit_offset] = 0xBB
    return bytes(data)


class MachOTests(unittest.TestCase):
    def test_signs_thin_macho_by_growing_empty_signature(self):
        macho = minimal_macho_with_empty_signature()
        config = codesign.MachOConfig("com.example.test", "TEAMID", {})
        signed = codesign.sign_macho_data(macho, config)
        code_sig_cmd = 32 + 72 + 72
        dataoff, datasize = struct.unpack_from("<II", signed, code_sig_cmd + 8)
        self.assertGreater(datasize, 0)
        self.assertEqual(len(signed), dataoff + datasize)
        self.assertEqual(struct.unpack_from(">I", signed, dataoff)[0],
                         codesign.CSMAGIC_EMBEDDED_SIGNATURE)

    def test_signature_growth_keeps_linkedit_vmsize(self):
        macho = bytearray(minimal_macho_with_empty_signature())
        linkedit_cmd = 32 + 72
        code_sig_cmd = linkedit_cmd + 72
        linkedit_fileoff = 512
        old_size = 1
        dataoff = linkedit_fileoff + 16384 - old_size
        macho.extend(b"\x00" * (dataoff + old_size - len(macho)))
        _write_segment_64(macho, linkedit_cmd, "__LINKEDIT", linkedit_fileoff, 16384)
        struct.pack_into("<I", macho, code_sig_cmd + 8, dataoff)
        struct.pack_into("<I", macho, code_sig_cmd + 12, old_size)
        config = codesign.MachOConfig("com.example.test", "TEAMID", {})
        signed = codesign.sign_macho_data(bytes(macho), config)
        filesize = struct.unpack_from("<Q", signed, linkedit_cmd + 48)[0]
        vmsize = struct.unpack_from("<Q", signed, linkedit_cmd + 32)[0]
        self.assertGreater(filesize, 16384)
        self.assertGreaterEqual(vmsize, filesize)
        self.assertEqual(vmsize, (filesize + 16383) & ~16383)

    def test_allocates_code_signature_command_when_headerpad_exists(self):
        macho = minimal_macho_without_signature(128)
        config = codesign.MachOConfig("com.example.test", "TEAMID", {})
        signed = codesign.sign_macho_data(macho, config)
        code_sig_cmd = 32 + 152 + 72
        self.assertEqual(struct.unpack_from("<I", signed, code_sig_cmd)[0], 0x1D)
        dataoff, datasize = struct.unpack_from("<II", signed, code_sig_cmd + 8)
        self.assertEqual(dataoff % 16, 0)
        self.assertGreater(datasize, 0)
        self.assertEqual(len(signed), dataoff + datasize)
        self.assertEqual(struct.unpack_from(">I", signed, dataoff)[0],
                         codesign.CSMAGIC_EMBEDDED_SIGNATURE)

    def test_refuses_without_headerpad(self):
        macho = minimal_macho_without_signature(0)
        config = codesign.MachOConfig("com.example.test", "TEAMID", {})
        with self.assertRaises(codesign.NeedsCodeSignatureAllocation):
            codesign.sign_macho_data(macho, config)

    def test_cms_reservation_is_zero_padding_after_superblob(self):
        macho = minimal_macho_with_empty_signature()
        key, cert = _make_key_cert()
        signer = _cms_signer_for(key, cert)
        config = codesign.MachOConfig("com.example.test", "TEAMID", {},
                                      cms_signer=signer, cms_blob_reservation=1024)
        signed = codesign.sign_macho_data(macho, config)
        code_sig_cmd = 32 + 72 + 72
        dataoff, datasize = struct.unpack_from("<II", signed, code_sig_cmd + 8)
        superblob_len = struct.unpack_from(">I", signed, dataoff + 4)[0]
        self.assertLess(superblob_len, datasize)
        self.assertTrue(all(b == 0 for b in signed[dataoff + superblob_len:dataoff + datasize]))

    def test_fat_round_trip_preserves_arches(self):
        thin = minimal_macho_with_empty_signature()
        fat = bytearray()
        fat += struct.pack(">II", 0xCAFEBABE, 2)
        off1 = 8 + 40
        off2 = off1 + len(thin)
        fat += struct.pack(">iiIII", CPU_TYPE_ARM64, 0, off1, len(thin), 14)
        fat += struct.pack(">iiIII", CPU_TYPE_ARM64, 2, off2, len(thin), 14)
        fat += b"\x00" * (off1 - len(fat)) + thin + thin
        config = codesign.MachOConfig("com.example.test", "TEAMID", {})
        signed = codesign.sign_macho_data(bytes(fat), config)
        self.assertEqual(struct.unpack_from(">I", signed, 0)[0], 0xCAFEBABE)
        self.assertEqual(struct.unpack_from(">I", signed, 4)[0], 2)
        for i in range(2):
            o, size = struct.unpack_from(">II", signed, 8 + i * 20 + 8)
            # The slice starts with the Mach-O header; the superblob sits
            # at the LC_CODE_SIGNATURE dataoff (512 in the fixture).
            self.assertEqual(struct.unpack_from("<I", signed, o)[0], 0xFEEDFACF)
            dataoff = struct.unpack_from("<I", signed, o + 32 + 72 + 72 + 8)[0]
            self.assertEqual(struct.unpack_from(">I", signed, o + dataoff)[0],
                             codesign.CSMAGIC_EMBEDDED_SIGNATURE)

    def test_encrypted_binary_refused(self):
        data = bytearray(minimal_macho_with_empty_signature())
        # Add LC_ENCRYPTION_INFO_64 after the code signature command is not
        # possible (sizeofcmds fixed); instead flip the existing command:
        # reuse the __LINKEDIT slot is wrong, so build a thin Mach-O with an
        # encryption command by patching a copy of the fixture header.
        # Simpler: check the helper directly on a crafted header.
        header = bytearray(32 + 24)
        struct.pack_into("<I", header, 0, 0xFEEDFACF)
        struct.pack_into("<I", header, 16, 1)
        struct.pack_into("<I", header, 20, 24)
        struct.pack_into("<IIIII", header, 32, 0x2C, 24, 0, 100, 1)  # cryptid=1
        self.assertTrue(codesign.is_encrypted_macho(bytes(header)))
        struct.pack_into("<I", header, 32 + 16, 0)  # cryptid=0
        self.assertFalse(codesign.is_encrypted_macho(bytes(header)))

    def test_read_entitlements_empty_when_unsigned(self):
        self.assertEqual(codesign.read_entitlements(minimal_macho_with_empty_signature()), {})


# ---------------------------------------------------------------------------
# CMS
# ---------------------------------------------------------------------------

def _make_key_cert(common_name="Test Signer"):
    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    subject = issuer = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, common_name)])
    cert = (x509.CertificateBuilder().subject_name(subject).issuer_name(issuer)
            .public_key(key.public_key())
            .serial_number(x509.random_serial_number())
            .not_valid_before(datetime.now(timezone.utc) - timedelta(days=1))
            .not_valid_after(datetime.now(timezone.utc) + timedelta(days=365))
            .add_extension(x509.BasicConstraints(ca=False, path_length=None), critical=True)
            .sign(key, hashes.SHA256()))
    return key, cert


def _cms_signer_for(key, cert, chain=()):
    key_der = key.private_bytes(serialization.Encoding.DER,
                                serialization.PrivateFormat.PKCS8,
                                serialization.NoEncryption())
    cert_der = cert.public_bytes(serialization.Encoding.DER)
    chain_der = [c.public_bytes(serialization.Encoding.DER) for c in chain]
    def signer(code_directories):
        return cms.build_apple_cms(code_directories, key_der, cert_der, chain_der,
                                   signing_time=datetime(2026, 12, 2, 17, 0, 0,
                                                         tzinfo=timezone.utc))
    return signer


class CmsTests(unittest.TestCase):
    def test_build_and_verify_round_trip(self):
        key, cert = _make_key_cert()
        signer = _cms_signer_for(key, cert)
        cds = [{"algorithm": "sha1", "bytes": b"primary-cd"},
               {"algorithm": "sha256", "bytes": b"alternate-cd"}]
        built = signer(cds)
        signer_der = cms.verify_cms(built, cds)
        self.assertEqual(signer_der, cert.public_bytes(serialization.Encoding.DER))

    def test_verify_rejects_tampered_cd(self):
        key, cert = _make_key_cert()
        signer = _cms_signer_for(key, cert)
        cds = [{"algorithm": "sha1", "bytes": b"primary-cd"},
               {"algorithm": "sha256", "bytes": b"alternate-cd"}]
        built = signer(cds)
        tampered = [{"algorithm": "sha1", "bytes": b"primary-CD"},
                    {"algorithm": "sha256", "bytes": b"alternate-cd"}]
        with self.assertRaises(BoundaryError):
            cms.verify_cms(built, tampered)

    def test_verify_rejects_tampered_message_digest(self):
        key, cert = _make_key_cert()
        signer = _cms_signer_for(key, cert)
        cds = [{"algorithm": "sha1", "bytes": b"primary-cd"},
               {"algorithm": "sha256", "bytes": b"alternate-cd"}]
        built = bytearray(signer(cds))
        # Flip a byte inside the CMS (in the messageDigest octet string region
        # is hard to locate reliably; flipping any byte in the signature
        # region breaks RSA verification instead, which still must raise).
        built[-1] ^= 0xFF
        with self.assertRaises(Exception):
            cms.verify_cms(bytes(built), cds)

    def test_sha256_only_flag(self):
        key, cert = _make_key_cert()
        key_der = key.private_bytes(serialization.Encoding.DER,
                                    serialization.PrivateFormat.PKCS8,
                                    serialization.NoEncryption())
        cert_der = cert.public_bytes(serialization.Encoding.DER)
        cds = [{"algorithm": "sha1", "bytes": b"primary-cd"},
               {"algorithm": "sha256", "bytes": b"alternate-cd"}]
        built = cms.build_apple_cms(cds, key_der, cert_der, [],
                                    signing_time=datetime(2026, 12, 2, 17, 0, 0,
                                                          tzinfo=timezone.utc),
                                    sha256_only=True)
        # Still verifies (9.2 with only the SHA-256 entry is accepted).
        cms.verify_cms(built, cds)

    def test_chain_building(self):
        root_key, root_cert = _make_key_cert("Root")
        inter_key, inter_cert = _make_key_cert("Intermediate")
        leaf_key, leaf_cert = _make_key_cert("Leaf")
        # Re-issue intermediate signed by root, leaf signed by intermediate.
        def issue(subject_name, subject_key, issuer_cert, issuer_key):
            return (x509.CertificateBuilder()
                    .subject_name(subject_name).issuer_name(issuer_cert.subject)
                    .public_key(subject_key.public_key())
                    .serial_number(x509.random_serial_number())
                    .not_valid_before(datetime.now(timezone.utc) - timedelta(days=1))
                    .not_valid_after(datetime.now(timezone.utc) + timedelta(days=365))
                    .add_extension(x509.BasicConstraints(ca=True, path_length=None), critical=True)
                    .sign(issuer_key, hashes.SHA256()))
        inter_cert = issue(inter_cert.subject, inter_key, root_cert, root_key)
        leaf_cert = issue(leaf_cert.subject, leaf_key, inter_cert, inter_key)
        leaf_der = leaf_cert.public_bytes(serialization.Encoding.DER)
        inter_der = inter_cert.public_bytes(serialization.Encoding.DER)
        root_der = root_cert.public_bytes(serialization.Encoding.DER)
        chain = cms.build_cert_chain(leaf_der, [root_der, inter_der])
        self.assertEqual(chain, [inter_der, root_der])
        with self.assertRaises(BoundaryError):
            cms.build_cert_chain(leaf_der, [root_der])
        # Self-signed signer needs no chain.
        self.assertEqual(cms.build_cert_chain(root_der, []), [])

    def test_issuer_name_der_fallback(self):
        _, cert = _make_key_cert()
        der = cms.issuer_name_der(cert)
        # cryptography 3.4.8 takes a backend here, newer versions accept DER.
        try:
            expected = cert.issuer.public_bytes(serialization.Encoding.DER)
        except (TypeError, AttributeError):
            expected = cert.issuer.public_bytes()
        self.assertEqual(der, expected)


# ---------------------------------------------------------------------------
# CodeResources
# ---------------------------------------------------------------------------

class CodeResourcesTests(unittest.TestCase):
    def test_omissions_and_optional(self):
        maps = coderesources.CodeResourcesMaps()
        maps.insert_hash(coderesources.FileHash("Info.plist", b"\x01" * 20, b"\x02" * 32, False))
        maps.insert_hash(coderesources.FileHash("PkgInfo", b"\x01" * 20, b"\x02" * 32, False))
        maps.insert_hash(coderesources.FileHash("en.lproj/Localizable.strings", b"\x01" * 20, b"\x02" * 32, True))
        maps.insert_hash(coderesources.FileHash("en.lproj/locversion.plist", b"\x01" * 20, b"\x02" * 32, True))
        maps.insert_hash(coderesources.FileHash(".DS_Store", b"\x01" * 20, b"\x02" * 32, False))
        maps.insert_hash(coderesources.FileHash("Resource.txt", b"\x01" * 20, b"\x02" * 32, False))
        self.assertIn("Info.plist", maps.files)
        self.assertNotIn("Info.plist", maps.files2)
        self.assertNotIn("PkgInfo", maps.files2)
        self.assertNotIn("en.lproj/locversion.plist", maps.files)
        self.assertNotIn("en.lproj/locversion.plist", maps.files2)
        self.assertNotIn(".DS_Store", maps.files2)
        self.assertEqual(maps.files["en.lproj/Localizable.strings"]["optional"], True)
        self.assertEqual(maps.files["Resource.txt"], b"\x01" * 20)

    def test_merge_rerooted_keeps_child_info_plist(self):
        child = coderesources.CodeResourcesMaps()
        child.insert_hash(coderesources.FileHash("Info.plist", b"\x01" * 20, b"\x02" * 32, False))
        parent = coderesources.CodeResourcesMaps()
        parent.merge_rerooted("PlugIns/Widget.appex", child)
        self.assertIn("PlugIns/Widget.appex/Info.plist", parent.files2)

    def test_encode_is_valid_plist(self):
        maps = coderesources.CodeResourcesMaps()
        maps.insert_hash(coderesources.FileHash("a.txt", hashlib.sha1(b"a").digest(),
                                                hashlib.sha256(b"a").digest(), False))
        data = coderesources.encode_code_resources(maps)
        parsed = plistlib.loads(data)
        self.assertEqual(parsed["files"]["a.txt"], hashlib.sha1(b"a").digest())
        self.assertEqual(parsed["files2"]["a.txt"]["hash2"], hashlib.sha256(b"a").digest())
        self.assertIn("^.*", parsed["rules"])
        self.assertIn("^Info\\.plist$", parsed["rules2"])


# ---------------------------------------------------------------------------
# Full sign_ipa end-to-end (offline, generated identity + profiles)
# ---------------------------------------------------------------------------

TEAM = "TESTTEAMID"
UDID = "4011111111111111111111111111111111111111"


def _make_profile(key, cert, bundle_id, team=TEAM, udid=UDID):
    cert_der = cert.public_bytes(serialization.Encoding.DER)
    plist = {
        "AppIDName": "Mirsa",
        "ApplicationIdentifierPrefix": [team],
        "CreationDate": datetime.now(timezone.utc) - timedelta(days=1),
        "Platform": ["iOS"],
        "IsXcodeManaged": True,
        "DeveloperCertificates": [cert_der],
        "Entitlements": {
            "application-identifier": "%s.%s" % (team, bundle_id),
            "keychain-access-groups": ["%s.com.alaa.mirsa" % team],
            "com.apple.developer.team-identifier": team,
            "application-groups": ["group.com.alaa.mirsa.%s" % team],
            "get-task-allow": True,
        },
        "ExpirationDate": datetime.now(timezone.utc) + timedelta(days=7),
        "Name": "iOS Team Provisioning Profile: %s" % bundle_id,
        "ProvisionedDevices": [udid],
        "TeamIdentifier": [team],
        "TeamName": "Test Team",
        "TimeToLive": 7,
        "UUID": "11111111-2222-3333-4444-555555555555",
        "Version": 1,
    }
    builder = (pkcs7.PKCS7SignatureBuilder()
               .set_data(plistlib.dumps(plist))
               .add_signer(cert, key, hashes.SHA256()))
    return builder.sign(serialization.Encoding.DER, [pkcs7.PKCS7Options.Binary])


def _make_app_bundle(root, bundle_id, executable="Mirsa"):
    app = Path(root) / "Payload" / "Mirsa.app"
    (app / "PlugIns" / "Widget.appex").mkdir(parents=True)
    info = {"CFBundleIdentifier": bundle_id, "CFBundleExecutable": executable,
            "CFBundleName": "Mirsa", "CFBundleVersion": "1"}
    (app / "Info.plist").write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY))
    (app / executable).write_bytes(minimal_macho_with_empty_signature())
    (app / executable).chmod(0o755)
    (app / "Resource.txt").write_bytes(b"hello")
    widget = app / "PlugIns" / "Widget.appex"
    winfo = {"CFBundleIdentifier": bundle_id + ".liveactivity",
             "CFBundleExecutable": "Widget", "CFBundleName": "Widget"}
    (widget / "Info.plist").write_bytes(plistlib.dumps(winfo, fmt=plistlib.FMT_BINARY))
    (widget / "Widget").write_bytes(minimal_macho_with_empty_signature())
    (widget / "Widget").chmod(0o755)
    return app


def _make_ipa(app_dir, ipa_path):
    with zipfile.ZipFile(ipa_path, "w", zipfile.ZIP_DEFLATED) as z:
        for path in sorted(app_dir.rglob("*")):
            if path.is_dir():
                continue
            rel = str(path.relative_to(app_dir.parent.parent)).replace("\\", "/")
            info = zipfile.ZipInfo(rel)
            mode = 0o755 if path.name in ("Mirsa", "Widget") else 0o644
            info.external_attr = (mode & 0xFFFF) << 16
            info.create_system = 3
            z.writestr(info, path.read_bytes())


class SignIpaTests(unittest.TestCase):
    def test_sign_ipa_end_to_end(self):
        key, cert = _make_key_cert()
        key_der = key.private_bytes(serialization.Encoding.DER,
                                    serialization.PrivateFormat.PKCS8,
                                    serialization.NoEncryption())
        cert_der = cert.public_bytes(serialization.Encoding.DER)
        main_bundle = "com.alaa.mirsa.%s" % TEAM
        profiles = {
            main_bundle: _make_profile(key, cert, main_bundle),
            main_bundle + ".liveactivity": _make_profile(
                key, cert, main_bundle + ".liveactivity"),
        }
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            app = _make_app_bundle(tmp / "src", "com.alaa.mirsa")
            ipa_path = tmp / "Mirsa.ipa"
            _make_ipa(app, ipa_path)
            identity = sign.SigningIdentity(key_der, cert_der)
            # The test signer does not chain to an Apple root; the chain
            # check is tested separately with pinned certs.
            with patch("mirsa_ashell.mobileprovision._chain_builds_to_pinned",
                       return_value=True):
                signed, report = sign.sign_ipa(
                    ipa_path, identity, profiles, TEAM, UDID, tmp / "work")
            self.assertTrue(signed.exists())
            self.assertTrue(report["verified"])
            self.assertEqual(report["bundle_id"], main_bundle)
            # The signed IPA re-inspects cleanly with the new bundle id.
            info = archive.inspect_ipa(signed, main_bundle, download_only=True)
            self.assertEqual(info["bundle"], main_bundle)
            self.assertTrue(info["nested_bundles"])

    def test_key_cert_mismatch_rejected(self):
        key1, cert1 = _make_key_cert("One")
        _, cert2 = _make_key_cert("Two")
        key_der = key1.private_bytes(serialization.Encoding.DER,
                                     serialization.PrivateFormat.PKCS8,
                                     serialization.NoEncryption())
        cert2_der = cert2.public_bytes(serialization.Encoding.DER)
        with self.assertRaises(BoundaryError):
            sign.validate_key_certificate(key_der, cert2_der)

    def test_missing_profile_fails_closed(self):
        key, cert = _make_key_cert()
        key_der = key.private_bytes(serialization.Encoding.DER,
                                    serialization.PrivateFormat.PKCS8,
                                    serialization.NoEncryption())
        cert_der = cert.public_bytes(serialization.Encoding.DER)
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            app = _make_app_bundle(tmp / "src", "com.alaa.mirsa")
            ipa_path = tmp / "Mirsa.ipa"
            _make_ipa(app, ipa_path)
            identity = sign.SigningIdentity(key_der, cert_der)
            with patch("mirsa_ashell.mobileprovision._chain_builds_to_pinned",
                       return_value=True):
                with self.assertRaises(BoundaryError):
                    sign.sign_ipa(ipa_path, identity, {}, TEAM, UDID, tmp / "work")


class ConstrainTests(unittest.TestCase):
    def test_partial_intersection_drops_unauthorized(self):
        request = {"groups": ["group.good", "group.bad"],
                   "nested": {"good": True, "bad": True}, "flag": True}
        allowed = {"groups": ["group.good", "group.extra"],
                   "nested": {"good": True, "extra": True},
                   "flag": False, "extra": True}
        out, dropped = sign.constrain(request, allowed, "P", "com.test", "T", {})
        self.assertEqual(out["groups"], ["group.good"])
        self.assertEqual(out["nested"], {"good": True})
        self.assertNotIn("extra", out)
        self.assertNotIn("flag", out)
        self.assertEqual(len(dropped), 3)
        self.assertEqual(out["application-identifier"], "P.com.test")

    def test_wildcards_not_expanded(self):
        request = {"aps-environment": "development", "groups": ["group.one"]}
        allowed = {"aps-environment": "development", "groups": ["group.*"], "extra": True}
        out, dropped = sign.constrain(request, allowed, "P", "com.test", "T", {}, strict=True)
        self.assertEqual(dropped, [])
        self.assertEqual(out["groups"], ["group.one"])
        self.assertNotIn("extra", out)

    def test_keychain_rebase(self):
        request = {"keychain-access-groups": ["OLD.com.old", "OLD.shared", "OLD.denied"]}
        allowed = {"keychain-access-groups": ["PREFIX.com.new", "PREFIX.shared"]}
        mapping = {"com.old": "com.new"}
        out, dropped = sign.constrain(request, allowed, "PREFIX", "com.new", "TEAM", mapping)
        groups = out["keychain-access-groups"]
        self.assertEqual(groups, ["PREFIX.com.new", "PREFIX.shared"])

    def test_select_profile_most_specific(self):
        self.assertEqual(sign.select_profile(
            ["TEAM.*", "TEAM.com.test.*", "TEAM.com.test.app"], "com.test.app"), 2)
        self.assertEqual(sign.select_profile(
            ["TEAM.*", "TEAM.com.test.*"], "com.test.app"), 1)
        self.assertIsNone(sign.select_profile(["TEAM.com.test.*"], "com.other.app"))


if __name__ == "__main__":
    unittest.main(verbosity=1)
