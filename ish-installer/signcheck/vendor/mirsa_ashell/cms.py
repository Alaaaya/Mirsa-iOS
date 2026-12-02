"""Apple CMS (PKCS#7 SignedData) builder/verifier for code signing.

cryptography 3.4.8 ships PKCS7SignatureBuilder but it cannot express the
two Apple custom signed attributes (1.2.840.113635.100.9.2 CodeDirectory
digest, 1.2.840.113635.100.9.1 cdhashes), so CMS is assembled by hand
from DER primitives (der.py). RSA primitive, hashes and X.509 parsing
come from cryptography 3.4.8.

Layout (RFC 5652, detached):
  ContentInfo { signedData, [0] SignedData }
  SignedData { v1, digestAlgorithms {SHA-256}, encapContentInfo {id-data,
    no eContent}, certificates [0] SET OF certs, signerInfos {SignerInfo} }
  SignerInfo { v1, sid IssuerAndSerialNumber, digestAlgorithm SHA-256,
    signedAttrs [0] SET OF, signatureAlgorithm rsaEncryption,
    signature OCTET STRING }
Signed attributes (one DER-sorted SET OF): contentType, signingTime,
messageDigest (SHA-256 of the primary CodeDirectory), 9.2, 9.1.
The RSA signature input is the signedAttrs re-wrapped as a plain SET OF
(tag 0x31), NOT the [0] context tag it carries inside SignerInfo.
signatureAlgorithm is plain rsaEncryption (1.2.840.113549.1.1.1); the
digest is named by digestAlgorithm, not by the signature algorithm.
"""
import hashlib
import plistlib
from datetime import datetime, timezone

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import padding

from .der import (der_context, der_integer, der_integer_bytes, der_null,
                  der_octet_string, der_oid, der_sequence, der_set_of_sorted,
                  der_time, der_tlv, read_children, read_tlv)
from .errors import BoundaryError
from .mobileprovision import (APPLE_ROOT_CA_DER_B64, APPLE_WWDR_G3_DER_B64)
import base64

OID_SIGNED_DATA = "1.2.840.113549.1.7.2"
OID_DATA = "1.2.840.113549.1.7.1"
OID_SHA1 = "1.3.14.3.2.26"
OID_SHA256 = "2.16.840.1.101.3.4.2.1"
OID_RSA_ENCRYPTION = "1.2.840.113549.1.1.1"
OID_CONTENT_TYPE = "1.2.840.113549.1.9.3"
OID_SIGNING_TIME = "1.2.840.113549.1.9.5"
OID_MESSAGE_DIGEST = "1.2.840.113549.1.9.4"
OID_APPLE_CD_DIGEST = "1.2.840.113635.100.9.2"
OID_APPLE_CDHASHES = "1.2.840.113635.100.9.1"

HASH_OID = {"sha1": OID_SHA1, "sha256": OID_SHA256}


def _load_cert(der):
    return x509.load_der_x509_certificate(der)


def _cert_der(cert):
    return cert.public_bytes(serialization.Encoding.DER)


def issuer_name_der(cert):
    """DER of the certificate's issuer Name. Prefers the cryptography API;
    falls back to slicing the issuer TLV out of the TBS certificate."""
    try:
        return cert.issuer.public_bytes(serialization.Encoding.DER)
    except Exception:
        pass
    tbs = cert.tbs_certificate_bytes
    tag, _, _, _, total = read_tlv(tbs, 0)
    if tag != 0x30:
        raise BoundaryError("TBS is not a SEQUENCE")
    # Children of the TBS SEQUENCE.
    _, _, _, value_off, _ = read_tlv(tbs, 0)
    offset = value_off
    first_tag, _, _, _, first_total = read_tlv(tbs, offset)
    if first_tag == 0xA0:  # [0] version, optional
        offset += first_total
    # INTEGER serial, then SEQUENCE algorithm, then SEQUENCE issuer.
    for _ in range(2):
        _, _, _, _, total = read_tlv(tbs, offset)
        offset += total
    tag, _, _, _, total = read_tlv(tbs, offset)
    if tag != 0x30:
        raise BoundaryError("TBS issuer is not a SEQUENCE")
    return tbs[offset:offset + total]


def build_cert_chain(signer_der, candidates):
    """Walk issuer->subject links from the signer through candidates.

    Returns the chain WITHOUT the signer cert itself, signer-issuer first,
    ending at a self-signed root. Raises on a missing issuer or a cycle.
    """
    signer = _load_cert(signer_der)
    if signer.subject == signer.issuer:
        return []
    pool = []
    for der in candidates:
        cert = _load_cert(der)
        if _cert_der(cert) not in [_cert_der(c) for c in pool]:
            pool.append(cert)
    chain = []
    seen = set()
    issuer = signer.issuer
    while True:
        match = None
        for cert in pool:
            if cert.subject == issuer:
                match = cert
                break
        if match is None:
            raise BoundaryError("Missing issuer certificate for the code-signing chain")
        der = _cert_der(match)
        if der in seen:
            raise BoundaryError("Certificate chain contains a cycle")
        seen.add(der)
        chain.append(der)
        if match.subject == match.issuer:
            return chain
        issuer = match.issuer


def bundled_apple_chain_candidates():
    """WWDR G3 + Apple Root CA (public certs, same as mobileprovision pins)."""
    return [base64.b64decode(APPLE_WWDR_G3_DER_B64),
            base64.b64decode(APPLE_ROOT_CA_DER_B64)]


def _algorithm_identifier(oid):
    return der_sequence(der_oid(oid), der_null())


def _attribute(oid, values):
    """Attribute SEQUENCE { OID, SET OF values } (values already DER)."""
    return der_sequence(der_oid(oid), der_set_of_sorted(*values))


def _cd_digest_attribute(code_directories, sha256_only=False):
    """1.2.840.113635.100.9.2: SET OF SEQUENCE { hash-alg OID, digest }.

    Default is BOTH CodeDirectories (Apple-canonical); zsign lists only
    SHA-256. Both forms are accepted in the wild; settle by device test.
    """
    values = []
    for cd in code_directories:
        if sha256_only and cd["algorithm"] != "sha256":
            continue
        digest = hashlib.new(cd["algorithm"], cd["bytes"]).digest()
        values.append(der_sequence(
            der_oid(HASH_OID[cd["algorithm"]]),
            der_octet_string(digest)))
    if not values:
        raise BoundaryError("Cannot build CMS without a SHA-256 CodeDirectory")
    return _attribute(OID_APPLE_CD_DIGEST, values)


def _cdhashes_attribute(code_directories):
    """1.2.840.113635.100.9.1: OCTET STRING of XML plist {"cdhashes": [...]}.

    cdhash = first 20 bytes of the CodeDirectory digest, primary first.
    """
    cdhashes = []
    for cd in code_directories:
        digest = hashlib.new(cd["algorithm"], cd["bytes"]).digest()
        cdhashes.append(digest[:20])
    plist = {"cdhashes": cdhashes}
    xml = plistlib.dumps(plist, fmt=plistlib.FMT_XML)
    if not xml.endswith(b"\n"):
        xml += b"\n"
    return _attribute(OID_APPLE_CDHASHES, [der_octet_string(xml)])


def build_apple_cms(code_directories, key_der, cert_der, chain_der,
                    signing_time=None, sha256_only=False):
    """Build a detached Apple CMS SignedData over the CodeDirectories.

    code_directories: list of {"algorithm": "sha1"|"sha256", "bytes": ...},
    primary (SHA-1) first. key_der: PKCS#8 (or PKCS#1) RSA private key DER.
    cert_der: signer certificate DER. chain_der: chain certs (no signer).
    signing_time: aware datetime, or None to omit the attribute.
    Returns the CMS bytes.
    """
    if not code_directories:
        raise BoundaryError("Cannot build CMS without a CodeDirectory")
    primary = code_directories[0]
    message_digest = hashlib.sha256(primary["bytes"]).digest()

    key = serialization.load_der_private_key(key_der, password=None)
    cert = _load_cert(cert_der)

    attrs = []
    attrs.append(_attribute(OID_CONTENT_TYPE, [der_oid(OID_DATA)]))
    if signing_time is not None:
        attrs.append(_attribute(OID_SIGNING_TIME, [der_time(signing_time)]))
    attrs.append(_attribute(OID_MESSAGE_DIGEST, [der_octet_string(message_digest)]))
    attrs.append(_cd_digest_attribute(code_directories, sha256_only=sha256_only))
    attrs.append(_cdhashes_attribute(code_directories))

    # SignedAttrs as a plain SET OF (tag 0x31) is the RSA signature input;
    # inside SignerInfo it carries the [0] context tag with the same content.
    attrs_content = b"".join(sorted(attrs))
    signed_attrs_set = der_tlv(0x31, attrs_content)
    signature = key.sign(signed_attrs_set, padding.PKCS1v15(), hashes.SHA256())

    sid = der_sequence(issuer_name_der(cert), der_integer(cert.serial_number))
    signer_info = der_sequence(
        der_integer(1),
        sid,
        _algorithm_identifier(OID_SHA256),
        der_context(0, attrs_content),
        _algorithm_identifier(OID_RSA_ENCRYPTION),
        der_octet_string(signature))

    # Certificates [0] IMPLICIT SET OF: signer + chain, deduped, DER-sorted.
    all_certs = []
    for der in list(chain_der) + [cert_der]:
        if der not in all_certs:
            all_certs.append(der)
    certs_field = der_context(0, b"".join(sorted(all_certs)))

    signed_data = der_sequence(
        der_integer(1),
        der_set_of_sorted(_algorithm_identifier(OID_SHA256)),
        der_sequence(der_oid(OID_DATA)),
        certs_field,
        der_set_of_sorted(signer_info))

    content_info = der_sequence(
        der_oid(OID_SIGNED_DATA),
        der_context(0, signed_data, constructed=True))
    return content_info


def _parse_cms(cms):
    """Parse CMS into its parts. Returns a dict of raw DER pieces."""
    tag, _, _, _, total = read_tlv(cms, 0)
    if tag != 0x30 or total != len(cms):
        raise BoundaryError("CMS is not a single SEQUENCE")
    _, _, _, value_off, _ = read_tlv(cms, 0)
    parts = list(read_children(cms[value_off:]))
    if len(parts) != 2:
        raise BoundaryError("ContentInfo must have OID + [0] content")
    oid_tag, oid_value, _ = parts[0]
    if oid_tag != 0x06:
        raise BoundaryError("ContentInfo OID missing")
    # Decode the OID value bytes back to dotted form.
    oid = _decode_oid(oid_value)
    if oid != OID_SIGNED_DATA:
        raise BoundaryError("ContentInfo is not signedData")
    ctx_tag, ctx_value, _ = parts[1]
    if ctx_tag != 0xA0:
        raise BoundaryError("SignedData [0] missing")
    # ctx_value is the full SignedData SEQUENCE DER; read its children.
    _, _, _, sd_value_off, _ = read_tlv(ctx_value, 0)
    sd_children = list(read_children(ctx_value[sd_value_off:]))
    if len(sd_children) != 5:
        raise BoundaryError("SignedData must have 5 fields")
    version_tag, version_value, _ = sd_children[0]
    digest_algs_tag, digest_algs_value, _ = sd_children[1]
    encap_tag, encap_value, _ = sd_children[2]
    certs_tag, certs_value, certs_full = sd_children[3]
    signers_tag, signers_value, _ = sd_children[4]
    if version_tag != 0x02 or int.from_bytes(version_value, "big") != 1:
        raise BoundaryError("SignedData version is not 1")
    if digest_algs_tag != 0x31:
        raise BoundaryError("digestAlgorithms is not a SET OF")
    if encap_tag != 0x30:
        raise BoundaryError("encapContentInfo is not a SEQUENCE")
    encap_parts = list(read_children(encap_value))
    if len(encap_parts) != 1 or encap_parts[0][0] != 0x06:
        raise BoundaryError("encapContentInfo must be id-data with no eContent")
    if _decode_oid(encap_parts[0][1]) != OID_DATA:
        raise BoundaryError("encapContentInfo is not id-data")
    if certs_tag != 0xA0:
        raise BoundaryError("certificates [0] missing")
    if signers_tag != 0x31:
        raise BoundaryError("signerInfos is not a SET OF")
    signer_parts = list(read_children(signers_value))
    if len(signer_parts) != 1:
        raise BoundaryError("Expected exactly one SignerInfo")
    si_tag, si_value, si_full = signer_parts[0]
    if si_tag != 0x30:
        raise BoundaryError("SignerInfo is not a SEQUENCE")
    si_children = list(read_children(si_value))
    if len(si_children) != 6:
        raise BoundaryError("SignerInfo must have 6 fields")
    return {
        "digest_algorithms": digest_algs_value,
        "certificates": [c for _, _, c in read_children(certs_value)],
        "signer_info": si_children,
        "signer_info_full": si_full,
    }


def _decode_oid(value):
    """Decode OID value bytes to dotted string."""
    if not value:
        raise BoundaryError("Empty OID")
    first = value[0]
    arcs = [first // 40, first % 40]
    current = 0
    for b in value[1:]:
        current = (current << 7) | (b & 0x7F)
        if not b & 0x80:
            arcs.append(current)
            current = 0
    if current:
        raise BoundaryError("Truncated OID")
    return ".".join(str(a) for a in arcs)


def _signed_attrs(si_children):
    """Return (attrs_content_bytes, attrs_list, signature, digest_alg_oid)."""
    version_tag, version_value, _ = si_children[0]
    sid_tag, sid_value, _ = si_children[1]
    digest_tag, digest_value, _ = si_children[2]
    attrs_tag, attrs_value, _ = si_children[3]
    sigalg_tag, sigalg_value, _ = si_children[4]
    sig_tag, sig_value, _ = si_children[5]
    if version_tag != 0x02 or int.from_bytes(version_value, "big") != 1:
        raise BoundaryError("SignerInfo version is not 1")
    if sid_tag != 0x30:
        raise BoundaryError("SignerInfo sid is not a SEQUENCE")
    if digest_tag != 0x30:
        raise BoundaryError("SignerInfo digestAlgorithm is not a SEQUENCE")
    if attrs_tag != 0xA0:
        raise BoundaryError("SignerInfo signedAttrs [0] missing")
    if sigalg_tag != 0x30:
        raise BoundaryError("SignerInfo signatureAlgorithm is not a SEQUENCE")
    if sig_tag != 0x04:
        raise BoundaryError("SignerInfo signature is not an OCTET STRING")
    sid_parts = list(read_children(sid_value))
    if len(sid_parts) != 2:
        raise BoundaryError("IssuerAndSerialNumber must have 2 fields")
    digest_parts = list(read_children(digest_value))
    if len(digest_parts) != 2 or digest_parts[0][0] != 0x06:
        raise BoundaryError("digestAlgorithm malformed")
    if _decode_oid(digest_parts[0][1]) != OID_SHA256:
        raise BoundaryError("digestAlgorithm is not SHA-256")
    sigalg_parts = list(read_children(sigalg_value))
    if len(sigalg_parts) != 2 or sigalg_parts[0][0] != 0x06:
        raise BoundaryError("signatureAlgorithm malformed")
    if _decode_oid(sigalg_parts[0][1]) != OID_RSA_ENCRYPTION:
        raise BoundaryError("signatureAlgorithm is not rsaEncryption")
    attr_list = list(read_children(attrs_value))
    return attrs_value, attr_list, sig_value, sid_parts


def _attr_values(attr_list, oid):
    """Find an attribute by OID; return its SET OF value DER list."""
    for tag, value, full in attr_list:
        if tag != 0x30:
            raise BoundaryError("Attribute is not a SEQUENCE")
        parts = list(read_children(value))
        if len(parts) != 2 or parts[0][0] != 0x06:
            raise BoundaryError("Attribute malformed")
        if _decode_oid(parts[0][1]) == oid:
            if parts[1][0] != 0x31:
                raise BoundaryError("Attribute values are not a SET OF")
            return [v for _, _, v in read_children(parts[1][1])]
    return None


def verify_cms(cms, code_directories):
    """Self-check a CMS built by build_apple_cms against the CodeDirectories.

    Verifies structure, messageDigest, both Apple attributes, and the RSA
    signature over the DER SET OF signedAttrs with the signer certificate's
    public key. Does NOT check Apple trust (no verification API in 3.4.8)
    and does NOT check the signer against a profile (caller's job).
    Returns the signer certificate DER.
    """
    parsed = _parse_cms(cms)
    attrs_value, attr_list, signature, sid_parts = _signed_attrs(parsed["signer_info"])
    if not code_directories:
        raise BoundaryError("Cannot verify CMS without a CodeDirectory")
    primary = code_directories[0]
    expected_md = hashlib.sha256(primary["bytes"]).digest()
    md_values = _attr_values(attr_list, OID_MESSAGE_DIGEST)
    if not md_values or len(md_values) != 1:
        raise BoundaryError("messageDigest attribute missing")
    md_tag, _, _, _, _ = read_tlv(md_values[0], 0)
    if md_tag != 0x04:
        raise BoundaryError("messageDigest is not an OCTET STRING")
    _, _, _, md_off, _ = read_tlv(md_values[0], 0)
    if md_values[0][md_off:] != expected_md:
        raise BoundaryError("messageDigest does not match the primary CodeDirectory")

    # 9.2: each SEQUENCE { hash-alg OID, digest } must match a CD.
    digest_values = _attr_values(attr_list, OID_APPLE_CD_DIGEST)
    if not digest_values:
        raise BoundaryError("Apple CodeDirectory digest attribute missing")
    seen = set()
    for value in digest_values:
        parts = _seq_value(value)
        if len(parts) != 2 or parts[0][0] != 0x06 or parts[1][0] != 0x04:
            raise BoundaryError("Apple digest entry malformed")
        alg = _decode_oid(parts[0][1])
        digest = parts[1][1]
        match = [cd for cd in code_directories if HASH_OID[cd["algorithm"]] == alg]
        if not match:
            raise BoundaryError("Apple digest entry has no matching CodeDirectory")
        expected = hashlib.new(match[0]["algorithm"], match[0]["bytes"]).digest()
        if digest != expected:
            raise BoundaryError("Apple digest does not match its CodeDirectory")
        seen.add(alg)
    if OID_SHA256 not in seen:
        raise BoundaryError("Apple digest attribute lacks the SHA-256 entry")

    # 9.1: cdhashes plist must list digest[:20] per CD, primary first.
    hashes_values = _attr_values(attr_list, OID_APPLE_CDHASHES)
    if not hashes_values or len(hashes_values) != 1:
        raise BoundaryError("Apple cdhashes attribute missing")
    _, _, _, h_off, _ = read_tlv(hashes_values[0], 0)
    xml = hashes_values[0][h_off:]
    plist = plistlib.loads(xml)
    expected_hashes = []
    for cd in code_directories:
        digest = hashlib.new(cd["algorithm"], cd["bytes"]).digest()
        expected_hashes.append(digest[:20])
    if plist.get("cdhashes") != expected_hashes:
        raise BoundaryError("cdhashes do not match the CodeDirectories")

    # RSA-verify the signature over the signedAttrs as a plain SET OF.
    signed_attrs_set = der_tlv(0x31, attrs_value)
    issuer_der = sid_parts[0][2]
    serial = int.from_bytes(sid_parts[1][1], "big")
    signer_der = None
    for cert_der in parsed["certificates"]:
        cert = _load_cert(cert_der)
        if cert.serial_number == serial and issuer_name_der(cert) == issuer_der:
            signer_der = cert_der
            break
    if signer_der is None:
        raise BoundaryError("Signer certificate not found in CMS certificates")
    cert = _load_cert(signer_der)
    cert.public_key().verify(signature, signed_attrs_set,
                             padding.PKCS1v15(), hashes.SHA256())
    return signer_der


def _seq_value(tlv_bytes):
    """Children of a SEQUENCE TLV's value."""
    _, _, _, value_off, _ = read_tlv(tlv_bytes, 0)
    return list(read_children(tlv_bytes[value_off:]))
