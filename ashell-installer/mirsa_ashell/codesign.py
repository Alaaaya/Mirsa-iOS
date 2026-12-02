"""Mach-O code signing (thin + fat), CodeDirectory and superblob encoding.

Port of vendor/apple-codesign-quick/src/macho.rs + signature.rs.
All integers little-endian in the Mach-O header/load commands, big-endian
inside signature blobs. Page hashes are streamed in 4 KiB chunks; the
Mach-O itself is held as a bytearray (one binary at a time, ~30 MB for
Mirsa; TikTok-scale 140 MB IPAs are out of scope for v1).
"""
import hashlib
import plistlib
import struct

from .der import der_tlv
from .errors import BoundaryError

MH_MAGIC = 0xFEEDFACE
MH_MAGIC_64 = 0xFEEDFACF
MH_EXECUTE = 0x2
FAT_MAGIC = 0xCAFEBABE
FAT_MAGIC_64 = 0xCAFEBABF
LC_SEGMENT = 0x1
LC_SEGMENT_64 = 0x19
LC_CODE_SIGNATURE = 0x1D
LC_ENCRYPTION_INFO = 0x21
LC_ENCRYPTION_INFO_64 = 0x2C
LINKEDIT_DATA_COMMAND_SIZE = 16
PAGE_SIZE = 16 * 1024
CODE_SIGNATURE_ALIGNMENT = 16
CODEDIRECTORY_PAGE_SIZE = 4096
CODEDIRECTORY_PAGE_SIZE_LOG2 = 12
CODEDIRECTORY_HEADER_LEN = 88
CODEDIRECTORY_VERSION_EXECSEG = 0x20400
DEFAULT_CMS_BLOB_RESERVATION = 16 * 1024

CSSLOT_CODEDIRECTORY = 0
CSSLOT_REQUIREMENTS = 2
CSSLOT_ENTITLEMENTS = 5
CSSLOT_DER_ENTITLEMENTS = 7
CSSLOT_ALTERNATE_CODEDIRECTORIES = 0x1000
CSSLOT_SIGNATURESLOT = 0x10000

CSMAGIC_BLOBWRAPPER = 0xFADE0B01
CSMAGIC_REQUIREMENTS = 0xFADE0C01
CSMAGIC_CODEDIRECTORY = 0xFADE0C02
CSMAGIC_EMBEDDED_SIGNATURE = 0xFADE0CC0
CSMAGIC_EMBEDDED_ENTITLEMENTS = 0xFADE7171
CSMAGIC_EMBEDDED_DER_ENTITLEMENTS = 0xFADE7172

CS_EXECSEG_MAIN_BINARY = 0x1
CS_EXECSEG_ALLOW_UNSIGNED = 0x10
CS_EXECSEG_DEBUGGER = 0x20
CS_EXECSEG_JIT = 0x40
CS_EXECSEG_SKIP_LV = 0x80
CS_EXECSEG_CAN_LOAD_CDHASH = 0x100
CS_EXECSEG_CAN_EXEC_CDHASH = 0x200


class SignatureTooLarge(Exception):
    def __init__(self, actual, reserved):
        super().__init__("CMS signature %d exceeds reservation %d" % (actual, reserved))
        self.actual = actual
        self.reserved = reserved


class NeedsCodeSignatureAllocation(Exception):
    pass


# ---------------------------------------------------------------------------
# Entitlements
# ---------------------------------------------------------------------------

def entitlements_xml(entitlements):
    data = plistlib.dumps(entitlements, fmt=plistlib.FMT_XML)
    # plistlib appends a trailing newline; the Rust plist crate (and Apple
    # codesign) do not. Strip it so the bytes match the reference signer.
    # (The 9.1 cdhashes plist is the exception: it REQUIRES the newline.)
    if data.endswith(b"\n"):
        data = data[:-1]
    return data


def empty_requirements_blob():
    return struct.pack(">III", CSMAGIC_REQUIREMENTS, 12, 0)


def entitlements_blob(xml):
    return struct.pack(">II", CSMAGIC_EMBEDDED_ENTITLEMENTS, 8 + len(xml)) + xml


def _der_value(value, path):
    if isinstance(value, bool):
        return der_tlv(0x01, b"\xff" if value else b"\x00")
    if isinstance(value, int):
        if value < 0:
            raise BoundaryError("Unsupported entitlement value at %s" % path)
        body = value.to_bytes(max(1, (value.bit_length() + 7) // 8), "big")
        if body[0] & 0x80:
            body = b"\x00" + body
        return der_tlv(0x02, body)
    if isinstance(value, str):
        return der_tlv(0x0C, value.encode("utf-8"))
    if isinstance(value, list):
        body = b"".join(_der_value(v, "%s[%d]" % (path, i)) for i, v in enumerate(value))
        return der_tlv(0x30, body)
    if isinstance(value, dict):
        return der_tlv(0x31, _der_dictionary_body(value, path))
    raise BoundaryError("Unsupported entitlement value at %s" % path)


def _der_dictionary_body(entitlements, path):
    entries = []
    for key in sorted(entitlements.keys()):
        entry = der_tlv(0x0C, key.encode("utf-8"))
        entry += _der_value(entitlements[key], "%s.%s" % (path, key))
        entries.append((key, der_tlv(0x30, entry)))
    entries.sort(key=lambda kv: kv[0].encode("utf-8"))
    return b"".join(e for _, e in entries)


def der_entitlements(entitlements):
    """Apple versioned application envelope: 0x70 { 0x02 0x01 0x01, 0xB0 dict }."""
    body = der_tlv(0x02, b"\x01") + der_tlv(0xB0, _der_dictionary_body(entitlements, "$"))
    return der_tlv(0x70, body)


def der_entitlements_blob(entitlements):
    der = der_entitlements(entitlements)
    return struct.pack(">II", CSMAGIC_EMBEDDED_DER_ENTITLEMENTS, 8 + len(der)) + der


def entitlement_exec_flags(entitlements, is_main_binary):
    flags = CS_EXECSEG_MAIN_BINARY if is_main_binary else 0
    for key, flag in [
        ("get-task-allow", CS_EXECSEG_ALLOW_UNSIGNED),
        ("run-unsigned-code", CS_EXECSEG_ALLOW_UNSIGNED),
        ("com.apple.private.cs.debugger", CS_EXECSEG_DEBUGGER),
        ("dynamic-codesigning", CS_EXECSEG_JIT),
        ("com.apple.private.skip-library-validation", CS_EXECSEG_SKIP_LV),
        ("com.apple.private.amfi.can-load-cdhash", CS_EXECSEG_CAN_LOAD_CDHASH),
        ("com.apple.private.amfi.can-execute-cdhash", CS_EXECSEG_CAN_EXEC_CDHASH),
    ]:
        if entitlements.get(key) is True:
            flags |= flag
    return flags


# ---------------------------------------------------------------------------
# CodeDirectory / superblob
# ---------------------------------------------------------------------------

def _special_slots(is_executable, entitlements_blob_len):
    if is_executable:
        return 7
    if entitlements_blob_len == 0:
        return 2
    return 5


def hash_code_pages(data, code_limit):
    """Per-4KiB-page (SHA-1, SHA-256) pairs for data[:code_limit]."""
    hashes = []
    for start in range(0, code_limit, CODEDIRECTORY_PAGE_SIZE):
        page = data[start:min(start + CODEDIRECTORY_PAGE_SIZE, code_limit)]
        hashes.append((hashlib.sha1(page).digest(), hashlib.sha256(page).digest()))
    return hashes


def _code_directory_len(algorithm, identifier, team_id, code_limit,
                        is_executable, entitlements_blob_len):
    hash_len = 20 if algorithm == "sha1" else 32
    special = _special_slots(is_executable, entitlements_blob_len)
    code_slots = (code_limit + CODEDIRECTORY_PAGE_SIZE - 1) // CODEDIRECTORY_PAGE_SIZE
    return (CODEDIRECTORY_HEADER_LEN + len(identifier.encode()) + 1
            + len(team_id.encode()) + 1 + (special + code_slots) * hash_len)


def planned_superblob_len(identifier, team_id, code_limit, is_executable,
                          requirements_blob_len, entitlements_blob_len,
                          der_entitlements_blob_len, has_cms_signature,
                          cms_blob_reservation):
    count = (4 - (1 if entitlements_blob_len == 0 else 0)
             + (1 if der_entitlements_blob_len is not None else 0)
             + (1 if has_cms_signature else 0))
    total = 12 + count * 8
    total += _code_directory_len("sha1", identifier, team_id, code_limit,
                                 is_executable, entitlements_blob_len)
    total += _code_directory_len("sha256", identifier, team_id, code_limit,
                                 is_executable, entitlements_blob_len)
    total += requirements_blob_len + entitlements_blob_len
    if der_entitlements_blob_len is not None:
        total += der_entitlements_blob_len
    if has_cms_signature:
        total += cms_blob_reservation
    return total


def encode_code_directory(identifier, team_id, code_limit, is_executable,
                          requirements_blob, entitlements_blob_bytes,
                          der_entitlements_blob_bytes, info_plist,
                          code_resources, exec_base, exec_limit, exec_flags,
                          algorithm, page_hashes):
    """Encode one CodeDirectory. page_hashes: list of (sha1, sha256)."""
    hash_len = 20 if algorithm == "sha1" else 32
    hash_type = 1 if algorithm == "sha1" else 2
    special = _special_slots(is_executable, len(entitlements_blob_bytes))
    code_slots = len(page_hashes)
    ident = identifier.encode()
    team = team_id.encode()
    ident_offset = CODEDIRECTORY_HEADER_LEN
    team_offset = ident_offset + len(ident) + 1
    hash_offset = team_offset + len(team) + 1 + special * hash_len
    length = (CODEDIRECTORY_HEADER_LEN + len(ident) + 1 + len(team) + 1
              + (special + code_slots) * hash_len)
    out = bytearray()
    out += struct.pack(">IIIIIIIII", CSMAGIC_CODEDIRECTORY, length,
                       CODEDIRECTORY_VERSION_EXECSEG, 0, hash_offset,
                       ident_offset, special, code_slots,
                       code_limit if code_limit <= 0xFFFFFFFF else 0)
    out += bytes([hash_len, hash_type, 0, CODEDIRECTORY_PAGE_SIZE_LOG2])
    out += struct.pack(">IIII", 0, 0, team_offset, 0)
    out += struct.pack(">QQQQ",
                       code_limit if code_limit > 0xFFFFFFFF else 0,
                       exec_base, exec_limit, exec_flags)
    out += ident + b"\x00" + team + b"\x00"

    def push_digest(data_bytes):
        out.extend(hashlib.new(algorithm, data_bytes).digest())

    def push_zero():
        out.extend(b"\x00" * hash_len)

    # Special slots are stored in REVERSE slot order (highest slot first).
    if is_executable:
        if der_entitlements_blob_bytes is None:
            raise BoundaryError("Executable signatures require DER entitlements")
        push_digest(der_entitlements_blob_bytes)
        push_zero()
    if special > 2:
        push_digest(entitlements_blob_bytes)
        push_zero()
        if code_resources is not None:
            push_digest(code_resources)
        else:
            push_zero()
    push_digest(requirements_blob)
    if info_plist is not None:
        push_digest(info_plist)
    else:
        push_zero()
    for sha1, sha256 in page_hashes:
        out.extend(sha1 if algorithm == "sha1" else sha256)
    assert len(out) == length
    return bytes(out)


def signature_blob_wrapper(cms, reserved_len):
    actual_len = 8 + len(cms)
    if actual_len > reserved_len:
        raise SignatureTooLarge(actual_len, reserved_len)
    return struct.pack(">II", CSMAGIC_BLOBWRAPPER, actual_len) + cms


def encode_superblob(blobs):
    """blobs: list of (slot, bytes). Primary CodeDirectory first."""
    blobs = list(blobs)
    for i, (slot, _) in enumerate(blobs):
        if slot == CSSLOT_CODEDIRECTORY:
            blobs[0], blobs[i] = blobs[i], blobs[0]
            break
    total = 12 + len(blobs) * 8 + sum(len(b) for _, b in blobs)
    out = bytearray(struct.pack(">III", CSMAGIC_EMBEDDED_SIGNATURE, total, len(blobs)))
    offset = 12 + len(blobs) * 8
    for slot, b in blobs:
        out += struct.pack(">II", slot, offset)
        offset += len(b)
    for _, b in blobs:
        out += b
    return bytes(out)


def encode_embedded_signature(macho_data, code_limit, identifier, team_id,
                              is_executable, requirements_blob,
                              entitlements_blob_bytes,
                              der_entitlements_blob_bytes, info_plist,
                              code_resources, exec_base, exec_limit,
                              exec_flags, cms_signer, cms_blob_reservation):
    if code_limit > len(macho_data):
        raise BoundaryError("code limit %d exceeds Mach-O length %d"
                            % (code_limit, len(macho_data)))
    page_hashes = hash_code_pages(macho_data, code_limit)
    kwargs = dict(identifier=identifier, team_id=team_id, code_limit=code_limit,
                  is_executable=is_executable, requirements_blob=requirements_blob,
                  entitlements_blob_bytes=entitlements_blob_bytes,
                  der_entitlements_blob_bytes=der_entitlements_blob_bytes,
                  info_plist=info_plist, code_resources=code_resources,
                  exec_base=exec_base, exec_limit=exec_limit, exec_flags=exec_flags,
                  page_hashes=page_hashes)
    primary = encode_code_directory(algorithm="sha1", **kwargs)
    alternate = encode_code_directory(algorithm="sha256", **kwargs)

    signature_blob = None
    if cms_signer is not None:
        cms = cms_signer([
            {"algorithm": "sha1", "bytes": primary},
            {"algorithm": "sha256", "bytes": alternate},
        ])
        signature_blob = signature_blob_wrapper(cms, cms_blob_reservation)

    blobs = [(CSSLOT_CODEDIRECTORY, primary),
             (CSSLOT_REQUIREMENTS, requirements_blob)]
    if entitlements_blob_bytes or is_executable:
        blobs.append((CSSLOT_ENTITLEMENTS, entitlements_blob_bytes))
    if der_entitlements_blob_bytes is not None:
        blobs.append((CSSLOT_DER_ENTITLEMENTS, der_entitlements_blob_bytes))
    blobs.append((CSSLOT_ALTERNATE_CODEDIRECTORIES, alternate))
    if signature_blob is not None:
        blobs.append((CSSLOT_SIGNATURESLOT, signature_blob))
    return encode_superblob(blobs)


# ---------------------------------------------------------------------------
# Mach-O parsing
# ---------------------------------------------------------------------------

class MachOConfig:
    """Mirrors Rust MachOSigningConfig."""
    def __init__(self, identifier, team_id, entitlements, cms_signer=None,
                 info_plist=None, code_resources=None,
                 cms_blob_reservation=DEFAULT_CMS_BLOB_RESERVATION,
                 requirements=None, omit_entitlements=False):
        self.identifier = identifier
        self.team_id = team_id
        self.entitlements = entitlements if entitlements is not None else {}
        self.cms_signer = cms_signer
        self.info_plist = info_plist
        self.code_resources = code_resources
        self.cms_blob_reservation = cms_blob_reservation
        self.requirements = requirements
        self.omit_entitlements = omit_entitlements


def _align_to(value, alignment):
    return (value + alignment - 1) & ~(alignment - 1)


def _page_ceil(value):
    return _align_to(value, PAGE_SIZE)


class _ThinMachO:
    def __init__(self, data):
        self.data = bytearray(data)
        if len(self.data) < 28:
            raise BoundaryError("Mach-O header too small")
        magic = struct.unpack_from("<I", self.data, 0)[0]
        if magic == MH_MAGIC:
            self.is_64 = False
        elif magic == MH_MAGIC_64:
            self.is_64 = True
        else:
            raise BoundaryError("Unsupported Mach-O magic 0x%08x" % magic)
        self.header_size = 32 if self.is_64 else 28
        if len(self.data) < self.header_size:
            raise BoundaryError("Mach-O header too small")
        self.cputype = struct.unpack_from("<i", self.data, 4)[0]
        self.cpusubtype = struct.unpack_from("<i", self.data, 8)[0]
        self.filetype = struct.unpack_from("<I", self.data, 12)[0]
        self.ncmds = struct.unpack_from("<I", self.data, 16)[0]
        self.sizeofcmds = struct.unpack_from("<I", self.data, 20)[0]
        commands_end = self.header_size + self.sizeofcmds
        if len(self.data) < commands_end:
            raise BoundaryError("Mach-O load commands truncated")
        self.code_signature_command_offset = None
        self.linkedit_command_offset = None
        first_section_offset = None
        self.exec_base = 0
        self.exec_limit = 0
        offset = self.header_size
        for _ in range(self.ncmds):
            if offset + 8 > len(self.data):
                raise BoundaryError("Mach-O load command truncated")
            cmd, cmdsize = struct.unpack_from("<II", self.data, offset)
            if cmdsize < 8:
                raise BoundaryError("Mach-O load command smaller than 8 bytes")
            command_end = offset + cmdsize
            if command_end > commands_end:
                raise BoundaryError("Mach-O load command extends beyond sizeofcmds")
            if cmd in (LC_SEGMENT, LC_SEGMENT_64):
                first_section_offset = self._parse_segment(
                    offset, cmdsize, cmd, first_section_offset)
            elif cmd == LC_CODE_SIGNATURE:
                if cmdsize < LINKEDIT_DATA_COMMAND_SIZE:
                    raise BoundaryError("LC_CODE_SIGNATURE too small")
                self.code_signature_command_offset = offset
            offset = command_end
        if first_section_offset is not None and first_section_offset > commands_end:
            self.header_pad_limit = min(first_section_offset, len(self.data))
        else:
            self.header_pad_limit = len(self.data)

    def _parse_segment(self, offset, cmdsize, cmd, first_section_offset):
        is_64 = cmd == LC_SEGMENT_64
        min_size = 72 if is_64 else 56
        if cmdsize < min_size:
            raise BoundaryError("LC_SEGMENT too small")
        name = bytes(self.data[offset + 8:offset + 24]).split(b"\x00")[0].decode("utf-8", "replace")
        if is_64:
            fileoff, filesize = struct.unpack_from("<QQ", self.data, offset + 40)
            nsects = struct.unpack_from("<I", self.data, offset + 64)[0]
            sect_size, sect_off = 80, offset + 72
        else:
            fileoff, filesize = struct.unpack_from("<II", self.data, offset + 32)
            nsects = struct.unpack_from("<I", self.data, offset + 48)[0]
            sect_size, sect_off = 68, offset + 56
        if name == "__TEXT":
            self.exec_base = fileoff
            self.exec_limit = fileoff + filesize
        elif name == "__LINKEDIT":
            self.linkedit_command_offset = offset
        if sect_off + nsects * sect_size > offset + cmdsize:
            raise BoundaryError("LC_SEGMENT sections exceed cmdsize")
        for i in range(nsects):
            s = sect_off + i * sect_size
            if is_64:
                size = struct.unpack_from("<Q", self.data, s + 40)[0]
                file_offset = struct.unpack_from("<I", self.data, s + 48)[0]
                flags = struct.unpack_from("<I", self.data, s + 68)[0]
            else:
                size = struct.unpack_from("<I", self.data, s + 36)[0]
                file_offset = struct.unpack_from("<I", self.data, s + 40)[0]
                flags = struct.unpack_from("<I", self.data, s + 56)[0]
            if size != 0 and (flags & 0xFF) not in (0x1, 0x11):
                if file_offset != 0 and (first_section_offset is None
                                         or file_offset < first_section_offset):
                    first_section_offset = file_offset
        if nsects == 0 and fileoff != 0 and filesize != 0:
            if first_section_offset is None or fileoff < first_section_offset:
                first_section_offset = fileoff
        return first_section_offset

    def is_executable(self):
        return self.filetype == MH_EXECUTE

    def code_signature_offset(self):
        if self.code_signature_command_offset is None:
            return None
        return struct.unpack_from(
            "<I", self.data, self.code_signature_command_offset + 8)[0]

    def _linkedit_file_end(self):
        offset = self.linkedit_command_offset
        if offset is None:
            raise BoundaryError("Missing __LINKEDIT segment for code signature")
        cmd = struct.unpack_from("<I", self.data, offset)[0]
        if cmd == LC_SEGMENT:
            fileoff, filesize = struct.unpack_from("<II", self.data, offset + 32)
        elif cmd == LC_SEGMENT_64:
            fileoff, filesize = struct.unpack_from("<QQ", self.data, offset + 40)
        else:
            raise BoundaryError("__LINKEDIT command is not a segment command")
        return fileoff + filesize

    def _grow_linkedit(self, extra_file_size):
        offset = self.linkedit_command_offset
        if offset is None:
            raise BoundaryError("Missing __LINKEDIT segment for code signature")
        cmd = struct.unpack_from("<I", self.data, offset)[0]
        if cmd == LC_SEGMENT:
            filesize = struct.unpack_from("<I", self.data, offset + 36)[0]
            vmsize = struct.unpack_from("<I", self.data, offset + 28)[0]
            new_filesize = filesize + extra_file_size
            new_vmsize = max(vmsize, _page_ceil(new_filesize))
            struct.pack_into("<I", self.data, offset + 36, new_filesize)
            struct.pack_into("<I", self.data, offset + 28, new_vmsize)
        elif cmd == LC_SEGMENT_64:
            filesize = struct.unpack_from("<Q", self.data, offset + 48)[0]
            vmsize = struct.unpack_from("<Q", self.data, offset + 32)[0]
            new_filesize = filesize + extra_file_size
            new_vmsize = max(vmsize, _page_ceil(new_filesize))
            struct.pack_into("<Q", self.data, offset + 48, new_filesize)
            struct.pack_into("<Q", self.data, offset + 32, new_vmsize)
        else:
            raise BoundaryError("__LINKEDIT command is not a segment command")

    def _install_code_signature_command(self, signature_len):
        command_offset = self.header_size + self.sizeofcmds
        command_end = command_offset + LINKEDIT_DATA_COMMAND_SIZE
        if command_end > self.header_pad_limit:
            raise NeedsCodeSignatureAllocation(
                "No header padding for LC_CODE_SIGNATURE")
        if command_end > len(self.data):
            raise BoundaryError("Mach-O ended before available load command padding")
        if any(self.data[command_offset:command_end]):
            raise NeedsCodeSignatureAllocation(
                "Header padding for LC_CODE_SIGNATURE is not zero")
        struct.pack_into("<IIII", self.data, command_offset,
                         LC_CODE_SIGNATURE, LINKEDIT_DATA_COMMAND_SIZE, 0, 0)
        self.ncmds += 1
        self.sizeofcmds += LINKEDIT_DATA_COMMAND_SIZE
        struct.pack_into("<I", self.data, 16, self.ncmds)
        struct.pack_into("<I", self.data, 20, self.sizeofcmds)
        self.code_signature_command_offset = command_offset

    def _allocate_code_signature(self, command_offset, signature_len):
        linkedit_end = self._linkedit_file_end()
        if linkedit_end > len(self.data):
            raise BoundaryError("__LINKEDIT extends beyond the Mach-O slice")
        dataoff = _align_to(linkedit_end, CODE_SIGNATURE_ALIGNMENT)
        padding = dataoff - linkedit_end
        self._grow_linkedit(padding + signature_len)
        del self.data[linkedit_end:]
        self.data.extend(b"\x00" * (dataoff + signature_len - linkedit_end))
        struct.pack_into("<I", self.data, command_offset + 8, dataoff)
        struct.pack_into("<I", self.data, command_offset + 12, signature_len)

    def reserve_code_signature(self, signature_len):
        if self.code_signature_command_offset is None:
            self._install_code_signature_command(signature_len)
        command_offset = self.code_signature_command_offset
        dataoff, datasize = struct.unpack_from(
            "<II", self.data, command_offset + 8)
        if datasize == 0:
            return self._allocate_code_signature(command_offset, signature_len)
        if signature_len <= datasize:
            self.data[dataoff:dataoff + datasize] = b"\x00" * datasize
            return
        old_end = dataoff + datasize
        if old_end < len(self.data):
            raise BoundaryError(
                "Cannot grow a code signature that is not at the end of the Mach-O slice")
        self._grow_linkedit(signature_len - datasize)
        del self.data[dataoff:]
        self.data.extend(b"\x00" * signature_len)
        struct.pack_into("<I", self.data, command_offset + 8, dataoff)
        struct.pack_into("<I", self.data, command_offset + 12, signature_len)

    def write_code_signature(self, signature):
        command_offset = self.code_signature_command_offset
        if command_offset is None:
            raise BoundaryError("Missing LC_CODE_SIGNATURE")
        dataoff, datasize = struct.unpack_from(
            "<II", self.data, command_offset + 8)
        if len(signature) > datasize:
            raise BoundaryError("Encoded signature exceeded reserved LC_CODE_SIGNATURE size")
        end = dataoff + datasize
        if end > len(self.data):
            raise BoundaryError("Code signature region out of bounds")
        self.data[dataoff:dataoff + len(signature)] = signature
        self.data[dataoff + len(signature):end] = b"\x00" * (end - dataoff - len(signature))


def _next_reservation(current, actual):
    doubled = max(current * 2, DEFAULT_CMS_BLOB_RESERVATION)
    return _align_to(max(doubled, actual), 4096)


def _sign_thin(data, config):
    macho = _ThinMachO(data)
    requirements = (config.requirements if config.requirements is not None
                    else empty_requirements_blob())
    entitlements_xml_bytes = entitlements_xml(config.entitlements)
    if config.omit_entitlements and not macho.is_executable():
        entitlements = b""
    else:
        entitlements = entitlements_blob(entitlements_xml_bytes)
    der_entitlements = (der_entitlements_blob(config.entitlements)
                        if macho.is_executable() else None)
    cms_reservation = config.cms_blob_reservation
    for _ in range(8):
        code_limit = macho.code_signature_offset()
        if code_limit is None:
            code_limit = len(macho.data)
        planned = planned_superblob_len(
            config.identifier, config.team_id, code_limit, macho.is_executable(),
            len(requirements), len(entitlements),
            len(der_entitlements) if der_entitlements is not None else None,
            config.cms_signer is not None, cms_reservation)
        macho.reserve_code_signature(planned)
        code_limit = macho.code_signature_offset()
        if code_limit is None:
            raise BoundaryError("Missing LC_CODE_SIGNATURE after reserve")
        exec_flags = entitlement_exec_flags(config.entitlements, macho.is_executable())
        try:
            signature = encode_embedded_signature(
                bytes(macho.data), code_limit, config.identifier, config.team_id,
                macho.is_executable(), requirements, entitlements,
                der_entitlements, config.info_plist, config.code_resources,
                macho.exec_base, macho.exec_limit, exec_flags,
                config.cms_signer, cms_reservation)
        except SignatureTooLarge as exc:
            cms_reservation = _next_reservation(cms_reservation, exc.actual)
            continue
        macho.write_code_signature(signature)
        return {"cputype": macho.cputype, "cpusubtype": macho.cpusubtype,
                "data": bytes(macho.data)}
    raise BoundaryError("CMS signature did not fit after repeated reservation growth")


def _parse_fat_arches(data):
    if len(data) < 4:
        raise BoundaryError("File is too small")
    magic = struct.unpack_from(">I", data, 0)[0]
    if magic == FAT_MAGIC_64:
        raise BoundaryError("64-bit fat Mach-O headers are not supported")
    if magic != FAT_MAGIC:
        return None
    if len(data) < 8:
        raise BoundaryError("Fat header truncated")
    nfat_arch = struct.unpack_from(">I", data, 4)[0]
    if 8 + nfat_arch * 20 > len(data):
        raise BoundaryError("Fat architecture table truncated")
    arches = []
    for i in range(nfat_arch):
        off = 8 + i * 20
        arch_off, size, align = struct.unpack_from(">III", data, off + 8)
        if arch_off + size > len(data):
            raise BoundaryError("Fat architecture slice out of bounds")
        arches.append({"offset": arch_off, "size": size, "align": align})
    return arches


def _rebuild_fat(arches):
    """arches: list of {cputype, cpusubtype, align, data}."""
    table_len = len(arches) * 20
    records = []
    cursor = 8 + table_len
    for arch in arches:
        alignment = 1 << arch["align"]
        cursor = _align_to(cursor, alignment)
        records.append((cursor, arch))
        cursor += len(arch["data"])
    if cursor > 0xFFFFFFFF:
        raise BoundaryError("Fat Mach-O exceeds 32-bit offsets")
    out = bytearray(8 + table_len)
    struct.pack_into(">II", out, 0, FAT_MAGIC, len(arches))
    for i, (offset, arch) in enumerate(records):
        rec = 8 + i * 20
        struct.pack_into(">iiIII", out, rec, arch["cputype"], arch["cpusubtype"],
                         offset, len(arch["data"]), arch["align"])
    for offset, arch in records:
        if len(out) < offset:
            out.extend(b"\x00" * (offset - len(out)))
        out.extend(arch["data"])
    return bytes(out)


def sign_macho_data(data, config):
    """Sign a thin or fat Mach-O in memory. Returns the signed bytes."""
    arches = _parse_fat_arches(data)
    if arches is None:
        return _sign_thin(data, config)["data"]
    signed = []
    for arch in arches:
        result = _sign_thin(data[arch["offset"]:arch["offset"] + arch["size"]], config)
        signed.append({"cputype": result["cputype"],
                       "cpusubtype": result["cpusubtype"],
                       "align": arch["align"], "data": result["data"]})
    return _rebuild_fat(signed)


def sign_macho_file(path, config):
    with open(path, "rb") as f:
        data = f.read()
    signed = sign_macho_data(data, config)
    with open(path, "wb") as f:
        f.write(signed)


# ---------------------------------------------------------------------------
# Entitlements extraction + encryption check (port of personal_nested.rs)
# ---------------------------------------------------------------------------

def _is_encrypted_thin(data):
    """Walk load commands; True if any LC_ENCRYPTION_INFO cryptid != 0."""
    if len(data) < 28:
        return False
    magic = struct.unpack_from("<I", data, 0)[0]
    if magic == MH_MAGIC:
        header_size = 28
    elif magic == MH_MAGIC_64:
        header_size = 32
    else:
        return False
    ncmds = struct.unpack_from("<I", data, 16)[0]
    offset = header_size
    for _ in range(ncmds):
        if offset + 8 > len(data):
            break
        cmd, cmdsize = struct.unpack_from("<II", data, offset)
        if cmd in (LC_ENCRYPTION_INFO, LC_ENCRYPTION_INFO_64):
            if cmdsize >= 20 and offset + 20 <= len(data):
                cryptid = struct.unpack_from("<I", data, offset + 16)[0]
                if cryptid != 0:
                    return True
        if cmdsize < 8:
            break
        offset += cmdsize
    return False


def is_encrypted_macho(data):
    """True if any Mach-O slice is FairPlay-encrypted (cryptid != 0)."""
    if len(data) >= 4:
        magic = struct.unpack_from(">I", data, 0)[0]
        if magic in (FAT_MAGIC, FAT_MAGIC_64):
            arches = _parse_fat_arches(data)
            if arches is None:
                return False
            return any(_is_encrypted_thin(data[a["offset"]:a["offset"] + a["size"]])
                       for a in arches)
    return _is_encrypted_thin(data)


def _superblob_entitlements(sig):
    if len(sig) < 12 or struct.unpack_from(">I", sig, 0)[0] != CSMAGIC_EMBEDDED_SIGNATURE:
        raise BoundaryError("Unsupported app signature format")
    total_len, count = struct.unpack_from(">II", sig, 4)
    if total_len > len(sig) or count > 1024 or 12 + count * 8 > total_len:
        raise BoundaryError("Invalid signature table")
    sig = sig[:total_len]
    result = None
    der_only = False
    for i in range(count):
        kind, offset = struct.unpack_from(">II", sig, 12 + i * 8)
        if offset + 8 > len(sig):
            raise BoundaryError("Invalid signature bounds")
        blob_magic, size = struct.unpack_from(">II", sig, offset)
        if offset < 12 + count * 8 or size < 8 or size > len(sig) - offset:
            raise BoundaryError("Invalid signature bounds")
        if kind == CSSLOT_ENTITLEMENTS:
            if blob_magic != CSMAGIC_EMBEDDED_ENTITLEMENTS or result is not None:
                raise BoundaryError("Invalid signature entitlements")
            value = plistlib.loads(sig[offset + 8:offset + size])
            if not isinstance(value, dict):
                raise BoundaryError("Invalid signature entitlements")
            result = value
        if kind == CSSLOT_DER_ENTITLEMENTS:
            der_only = True
    if der_only and result is None:
        raise BoundaryError("DER-only entitlements are not supported")
    return result if result is not None else {}


def read_entitlements(data):
    """Existing entitlements (slot 5) of a signed Mach-O, {} if unsigned.

    Refuses encrypted binaries and fat slices whose entitlements differ.
    """
    if is_encrypted_macho(data):
        raise BoundaryError("Encrypted Mach-O cannot be signed; decrypt first")
    if len(data) >= 4:
        magic = struct.unpack_from(">I", data, 0)[0]
        if magic in (FAT_MAGIC, FAT_MAGIC_64):
            arches = _parse_fat_arches(data)
            if arches is None:
                return {}
            result = None
            for a in arches:
                ent = read_entitlements(data[a["offset"]:a["offset"] + a["size"]])
                if result is not None and result != ent:
                    raise BoundaryError("Fat slice entitlements differ")
                result = ent
            return result if result is not None else {}
    magic = struct.unpack_from("<I", data, 0)[0]
    if magic == MH_MAGIC:
        header_size = 28
    elif magic == MH_MAGIC_64:
        header_size = 32
    else:
        raise BoundaryError("Not a Mach-O file")
    ncmds = struct.unpack_from("<I", data, 16)[0]
    offset = header_size
    found = None
    for _ in range(ncmds):
        if offset + 8 > len(data):
            break
        cmd, cmdsize = struct.unpack_from("<II", data, offset)
        if cmd == LC_CODE_SIGNATURE:
            if cmdsize < 16 or found is not None:
                raise BoundaryError("Invalid code signature command")
            dataoff, datasize = struct.unpack_from("<II", data, offset + 8)
            if datasize == 0:
                # Command present but no signature yet: unsigned.
                pass
            elif dataoff + datasize > len(data):
                raise BoundaryError("Invalid signature bounds")
            else:
                found = _superblob_entitlements(data[dataoff:dataoff + datasize])
        if cmdsize < 8:
            break
        offset += cmdsize
    return found if found is not None else {}
