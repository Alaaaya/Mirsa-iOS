use crate::error::{CodeSignError, Result};
use crate::file_bytes::read_file_bytes;
use crate::signature::{
    CmsSigner, CodeDirectoryParams, ExecutableSegment, SuperblobSizePlan, der_entitlements_blob,
    empty_requirements_blob, encode_embedded_signature, entitlement_exec_flags, entitlements_blob,
    entitlements_xml, planned_superblob_len_from_parts,
};
use byteorder::{BigEndian, ByteOrder, LittleEndian};
use plist::Dictionary;
use rayon::prelude::*;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{Condvar, Mutex, OnceLock};

const MH_MAGIC: u32 = 0xfeed_face;
const MH_MAGIC_64: u32 = 0xfeed_facf;
const MH_EXECUTE: u32 = 0x2;

const FAT_MAGIC: u32 = 0xcafe_babe;
const FAT_MAGIC_64: u32 = 0xcafe_babf;

const LC_SEGMENT: u32 = 0x1;
const LC_SEGMENT_64: u32 = 0x19;
const LC_CODE_SIGNATURE: u32 = 0x1d;

const LINKEDIT_DATA_COMMAND_SIZE: usize = 16;
const FAT_HEADER_SIZE: usize = 8;
const FAT_ARCH_SIZE: usize = 20;
const PAGE_SIZE: usize = 16 * 1024;
const CODE_SIGNATURE_ALIGNMENT: usize = 16;
const SECTION_TYPE: u32 = 0xff;
const S_ZEROFILL: u32 = 0x1;
const S_THREAD_LOCAL_ZEROFILL: u32 = 0x11;

pub const DEFAULT_CMS_BLOB_RESERVATION: usize = 16 * 1024;

/// A Mach-O above this size holds a full owned copy while its signature is
/// built, so only [`MAX_CONCURRENT_LARGE_SIGNS`] such signings may run at
/// once. With the default rayon pool (6 threads) TikTok's main executable
/// plus its big frameworks otherwise peak near ~2.5 GiB of anonymous memory
/// and jetsam. (#58, audit s-2)
const LARGE_SIGN_THRESHOLD: u64 = 32 * 1024 * 1024;
const MAX_CONCURRENT_LARGE_SIGNS: usize = 2;

fn needs_large_signing_permit(size: u64) -> bool {
    size > LARGE_SIGN_THRESHOLD
}

struct LargeSigningGate {
    available: Mutex<usize>,
    changed: Condvar,
}

fn large_signing_gate() -> &'static LargeSigningGate {
    static GATE: OnceLock<LargeSigningGate> = OnceLock::new();
    GATE.get_or_init(|| LargeSigningGate {
        available: Mutex::new(MAX_CONCURRENT_LARGE_SIGNS),
        changed: Condvar::new(),
    })
}

/// One large-signing permit; released on drop. A signing call never nests
/// another (the parent's executable signs only after its children are
/// done), and holders never wait on a second permit, so this cannot
/// deadlock.
struct LargeSigningPermit<'a> {
    gate: &'a LargeSigningGate,
}

impl<'a> LargeSigningPermit<'a> {
    fn acquire() -> Self {
        let gate = large_signing_gate();
        let mut available = gate.available.lock().unwrap_or_else(|e| e.into_inner());
        while *available == 0 {
            available = gate.changed.wait(available).unwrap_or_else(|e| e.into_inner());
        }
        *available -= 1;
        LargeSigningPermit { gate }
    }
}

impl Drop for LargeSigningPermit<'_> {
    fn drop(&mut self) {
        let mut available = self.gate.available.lock().unwrap_or_else(|e| e.into_inner());
        *available += 1;
        self.gate.changed.notify_one();
    }
}

#[derive(Clone)]
pub struct MachOSigningConfig<'a> {
    pub identifier: &'a str,
    pub team_id: &'a str,
    pub entitlements: &'a Dictionary,
    pub info_plist: Option<&'a [u8]>,
    pub code_resources: Option<&'a [u8]>,
    pub cms_signer: Option<&'a dyn CmsSigner>,
    pub cms_blob_reservation: usize,
    /// Requirements blob to embed (e.g. a designated requirement). Empty set when None.
    pub requirements: Option<&'a [u8]>,
    /// Container mode: leave out the entitlements blob on non-executables
    /// (as zsign / LiveContainer do for guest code).
    pub omit_entitlements: bool,
}

impl<'a> MachOSigningConfig<'a> {
    pub fn new(
        identifier: &'a str,
        team_id: &'a str,
        entitlements: &'a Dictionary,
        cms_signer: Option<&'a dyn CmsSigner>,
    ) -> Self {
        Self {
            identifier,
            team_id,
            entitlements,
            info_plist: None,
            code_resources: None,
            cms_signer,
            cms_blob_reservation: DEFAULT_CMS_BLOB_RESERVATION,
            requirements: None,
            omit_entitlements: false,
        }
    }
}

pub fn sign_macho_file(path: &Path, config: &MachOSigningConfig<'_>) -> Result<()> {
    // Bound large-file concurrency even on the COW path: signature growth
    // and fat rebuilding can still require an owned buffer. The permit covers
    // the whole call, including the fat-arch fan-out below.
    let size = fs::metadata(path)
        .map_err(|source| CodeSignError::io(path, source))?
        .len();
    let _permit = needs_large_signing_permit(size).then(LargeSigningPermit::acquire);
    // Memory-map the input instead of fs::read: mapped pages are
    // file-backed and reclaimable under pressure, while the Vec copy below
    // is the only anonymous memory this call holds.
    let mapped = read_file_bytes(path)?;
    // Thin executables keep untouched pages file-backed. Mutations are private
    // COW pages; unsupported mappings, signature growth and FAT rebuilding use
    // private disk stages instead of whole-executable owned output buffers.
    if let Some(arches) = parse_fat_arches(path, mapped.as_slice())? {
        let signed = sign_fat_disk(path, mapped.as_slice(), &arches, config)?;
        return write_signed_file(path, &signed);
    } else {
        let file = fs::File::open(path).map_err(|e| CodeSignError::io(path, e))?;
        // SAFETY: same immutable-source contract as read_file_bytes. MAP_PRIVATE
        // never changes the source. Output is atomically replaced below, never
        // truncated while either input mapping remains live.
        if let Ok(map) = unsafe { memmap2::MmapOptions::new().map_copy(&file) } {
            let signed = sign_thin_storage(path, SigningBytes::Mapped { len: map.len(), map }, config)?;
            write_signed_file(path, &signed.data)?;
            return Ok(());
        }
    }
    // Mapping failure must not silently allocate a multi-gigabyte Vec.
    let storage = disk_storage(path, mapped.as_slice())?;
    let signed = sign_thin_storage(path, storage, config)?;
    write_signed_file(path, &signed.data)?;
    Ok(())
}

fn disk_storage(path: &Path, bytes: &[u8]) -> Result<SigningBytes> {
    use std::io::Write;
    let mut file = tempfile::tempfile().map_err(|e| CodeSignError::io(path, e))?;
    for chunk in bytes.chunks(1 << 20) {
        file.write_all(chunk).map_err(|e| CodeSignError::io(path, e))?;
    }
    // SAFETY: unlinked private file, kept alive by SigningBytes.
    let map = unsafe { memmap2::MmapOptions::new().map_mut(&file) }
        .map_err(|e| CodeSignError::io(path, e))?;
    Ok(SigningBytes::Disk { map, len: bytes.len(), file })
}

/// File entry point signs FAT slices sequentially onto disk, never collecting
/// whole owned architectures plus another whole rebuilt executable in RAM.
fn sign_fat_disk(path: &Path, data: &[u8], arches: &[FatArch],
                 config: &MachOSigningConfig<'_>) -> Result<SigningBytes> {
    use std::io::{Seek, SeekFrom, Write};
    let mut file = tempfile::tempfile().map_err(|e| CodeSignError::io(path, e))?;
    let table_len = checked_mul(path, arches.len(), FAT_ARCH_SIZE, "fat architecture table")?;
    let mut header = vec![0u8; FAT_HEADER_SIZE + table_len];
    BigEndian::write_u32(&mut header[0..4], FAT_MAGIC);
    BigEndian::write_u32(&mut header[4..8], arches.len() as u32);
    let mut cursor = header.len();
    for (i, arch) in arches.iter().enumerate() {
        let storage = disk_storage(path, &data[arch.offset..arch.offset + arch.size])?;
        let signed = sign_thin_storage(path, storage, config)?;
        cursor = align_to(cursor, arch_alignment(path, arch.align)?);
        let end = checked_add(path, cursor, signed.data.len(), "fat Mach-O data")?;
        if end > u32::MAX as usize {
            return Err(CodeSignError::macho(path, "fat Mach-O exceeds 32-bit offsets"));
        }
        let at = FAT_HEADER_SIZE + i * FAT_ARCH_SIZE;
        BigEndian::write_i32(&mut header[at..at+4], signed.cputype);
        BigEndian::write_i32(&mut header[at+4..at+8], signed.cpusubtype);
        BigEndian::write_u32(&mut header[at+8..at+12], cursor as u32);
        BigEndian::write_u32(&mut header[at+12..at+16], signed.data.len() as u32);
        BigEndian::write_u32(&mut header[at+16..at+20], arch.align);
        file.seek(SeekFrom::Start(cursor as u64)).map_err(|e| CodeSignError::io(path, e))?;
        for chunk in signed.data.chunks(1 << 20) {
            file.write_all(chunk).map_err(|e| CodeSignError::io(path, e))?;
        }
        cursor = end;
    }
    file.seek(SeekFrom::Start(0)).map_err(|e| CodeSignError::io(path, e))?;
    file.write_all(&header).map_err(|e| CodeSignError::io(path, e))?;
    // SAFETY: private file has its final length; no external mutation.
    let map = unsafe { memmap2::MmapOptions::new().map_mut(&file) }
        .map_err(|e| CodeSignError::io(path, e))?;
    Ok(SigningBytes::Disk { map, len: cursor, file })
}

/// Bounded process-private hints, never permission to raw-copy an entry.
/// CRC is accumulated over the exact chunks written, not a second disk read.
fn signed_writes() -> &'static Mutex<std::collections::BTreeMap<PathBuf, (u64, u32)>> {
    static WRITES: OnceLock<Mutex<std::collections::BTreeMap<PathBuf, (u64, u32)>>> = OnceLock::new();
    WRITES.get_or_init(|| Mutex::new(std::collections::BTreeMap::new()))
}

/// Consumed by the archive writer. A stale hint can only force a rewrite
/// (or fail its CRC check), never bypass source provenance verification.
pub fn take_signed_write_crc(path: &Path) -> Option<(u64, u32)> {
    let path = fs::canonicalize(path).ok()?;
    signed_writes().lock().ok()?.remove(&path)
}

fn write_signed_file(path: &Path, bytes: &[u8]) -> Result<()> {
    use std::io::Write;
    let canonical = fs::canonicalize(path).map_err(|e| CodeSignError::io(path, e))?;
    // Invalidate any previous hint before truncation or a fallible write.
    if let Ok(mut writes) = signed_writes().lock() { writes.remove(&canonical); }
    let permissions = fs::metadata(&canonical).map_err(|e| CodeSignError::io(path, e))?.permissions();
    let parent = canonical.parent().ok_or_else(|| CodeSignError::macho(path, "missing signed file parent"))?;
    let mut file = tempfile::NamedTempFile::new_in(parent).map_err(|e| CodeSignError::io(path, e))?;
    file.as_file().set_permissions(permissions).map_err(|e| CodeSignError::io(path, e))?;
    let mut crc = crc32fast::Hasher::new();
    for chunk in bytes.chunks(1 << 20) {
        file.write_all(chunk).map_err(|e| CodeSignError::io(path, e))?;
        crc.update(chunk);
    }
    file.flush().map_err(|e| CodeSignError::io(path, e))?;
    file.persist(&canonical).map_err(|e| CodeSignError::io(path, e.error))?;
    if let Ok(mut writes) = signed_writes().lock() {
        // Eviction loses only the optimization; no filesystem sidecars.
        if writes.len() >= 4096 { writes.clear(); }
        writes.insert(canonical, (bytes.len() as u64, crc.finalize()));
    }
    Ok(())
}

pub fn sign_macho_data(
    path: &Path,
    data: &[u8],
    config: &MachOSigningConfig<'_>,
) -> Result<Vec<u8>> {
    if let Some(fat_arches) = parse_fat_arches(path, data)? {
        sign_fat_macho(path, data, fat_arches, config)
    } else {
        Ok(sign_thin_macho(path, data.to_vec(), config)?.data.into_vec())
    }
}

fn sign_macho_owned(
    path: &Path,
    data: Vec<u8>,
    config: &MachOSigningConfig<'_>,
) -> Result<Vec<u8>> {
    if let Some(fat_arches) = parse_fat_arches(path, &data)? {
        sign_fat_macho(path, &data, fat_arches, config)
    } else {
        Ok(sign_thin_macho(path, data, config)?.data.into_vec())
    }
}

// copies
fn sign_fat_macho(
    path: &Path,
    data: &[u8],
    fat_arches: Vec<FatArch>,
    config: &MachOSigningConfig<'_>,
) -> Result<Vec<u8>> {
    let signed_arches = fat_arches
        .par_iter()
        .map(|arch| {
            let bytes = data[arch.offset..arch.offset + arch.size].to_vec();
            let signed = sign_thin_macho(path, bytes, config)?;
            Ok(SignedArch {
                cputype: signed.cputype,
                cpusubtype: signed.cpusubtype,
                align: arch.align,
                data: signed.data.into_vec(),
            })
        })
        .collect::<Result<Vec<_>>>()?;

    rebuild_fat(path, &signed_arches)
}

fn sign_thin_macho(
    path: &Path,
    data: Vec<u8>,
    config: &MachOSigningConfig<'_>,
) -> Result<SignedThin> {
    sign_thin_storage(path, SigningBytes::Owned(data), config)
}

fn sign_thin_storage(
    path: &Path,
    data: SigningBytes,
    config: &MachOSigningConfig<'_>,
) -> Result<SignedThin> {
    let mut macho = ThinMachO::parse(path, data)?;

    let requirements = config
        .requirements
        .map(|r| r.to_vec())
        .unwrap_or_else(empty_requirements_blob);
    let entitlements_xml = entitlements_xml(config.entitlements)?;
    let entitlements = if config.omit_entitlements && !macho.is_executable() {
        Vec::new()
    } else {
        entitlements_blob(&entitlements_xml)
    };
    let der_entitlements = if macho.is_executable() {
        Some(der_entitlements_blob(config.entitlements)?)
    } else {
        None
    };

    let mut cms_blob_reservation = config.cms_blob_reservation;

    for _ in 0..8 {
        let code_limit = macho.code_signature_offset().unwrap_or(macho.data.len());
        let planned_len = planned_superblob_len_from_parts(SuperblobSizePlan {
            identifier: config.identifier,
            team_id: config.team_id,
            code_limit,
            is_executable: macho.is_executable(),
            requirements_blob_len: requirements.len(),
            entitlements_blob_len: entitlements.len(),
            der_entitlements_blob_len: der_entitlements.as_ref().map(Vec::len),
            has_cms_signature: config.cms_signer.is_some(),
            cms_blob_reservation,
        });

        macho.reserve_code_signature(planned_len)?;

        let code_limit = macho
            .code_signature_offset()
            .ok_or_else(|| CodeSignError::macho(path, "missing LC_CODE_SIGNATURE after reserve"))?;
        let exec_flags = entitlement_exec_flags(config.entitlements, macho.is_executable());
        let params = CodeDirectoryParams {
            identifier: config.identifier,
            team_id: config.team_id,
            macho_data: &macho.data,
            code_limit,
            executable_segment: ExecutableSegment {
                base: macho.exec_segment.base,
                limit: macho.exec_segment.limit,
                flags: exec_flags,
            },
            is_executable: macho.is_executable(),
            requirements_blob: &requirements,
            entitlements_blob: &entitlements,
            der_entitlements_blob: der_entitlements.as_deref(),
            info_plist: config.info_plist,
            code_resources: config.code_resources,
        };

        match encode_embedded_signature(&params, config.cms_signer, cms_blob_reservation) {
            Ok(signature) => {
                macho.write_code_signature(&signature)?;
                return Ok(SignedThin {
                    cputype: macho.cputype,
                    cpusubtype: macho.cpusubtype,
                    data: macho.data,
                });
            }
            Err(CodeSignError::SignatureTooLarge { actual, .. }) => {
                cms_blob_reservation = next_reservation(cms_blob_reservation, actual);
            }
            Err(err) => return Err(err),
        }
    }

    Err(CodeSignError::macho(
        path,
        "CMS signature did not fit after repeated reservation growth",
    ))
}

fn next_reservation(current: usize, actual: usize) -> usize {
    let doubled = current.saturating_mul(2).max(DEFAULT_CMS_BLOB_RESERVATION);
    align_to(doubled.max(actual), 4096)
}

/// A thin file only dirties load-command and signature pages. Keep the rest
/// reclaimable instead of materializing a second full executable in anonymous RAM.
#[derive(Debug)]
enum SigningBytes {
    Owned(Vec<u8>),
    Mapped { map: memmap2::MmapMut, len: usize },
    Disk { map: memmap2::MmapMut, len: usize, file: fs::File },
}
impl std::ops::Deref for SigningBytes {
    type Target = [u8];
    fn deref(&self) -> &[u8] {
        match self { Self::Owned(v) => v, Self::Mapped { map, len } | Self::Disk { map, len, .. } => &map[..*len] }
    }
}
impl std::ops::DerefMut for SigningBytes {
    fn deref_mut(&mut self) -> &mut [u8] {
        match self { Self::Owned(v) => v, Self::Mapped { map, len } | Self::Disk { map, len, .. } => &mut map[..*len] }
    }
}
impl SigningBytes {
    fn truncate(&mut self, end: usize) {
        match self { Self::Owned(v) => v.truncate(end), Self::Mapped { len, .. } | Self::Disk { len, .. } => *len = (*len).min(end) }
    }
    fn resize(&mut self, end: usize, value: u8) -> std::io::Result<()> {
        use std::io::Write;
        match self {
            Self::Owned(v) => v.resize(end, value),
            Self::Mapped { map, len } if end <= map.len() => {
                if end > *len { map[*len..end].fill(value); }
                *len = end;
            }
            Self::Mapped { map, len } => {
                // Growth used to clone the complete executable into a Vec.
                // Stage on an unlinked disk file, preserving private mutations.
                let mut file = tempfile::tempfile()?;
                for chunk in map[..*len].chunks(1 << 20) { file.write_all(chunk)?; }
                file.set_len(end as u64)?;
                // SAFETY: this file is privately owned, never externally truncated.
                let mut next = unsafe { memmap2::MmapOptions::new().map_mut(&file)? };
                if value != 0 { next[*len..end].fill(value); }
                *self = Self::Disk { map: next, len: end, file };
            }
            Self::Disk { map, len, file } => {
                if end > map.len() {
                    file.set_len(end as u64)?;
                    // SAFETY: private file only grows; the previous map stays valid.
                    *map = unsafe { memmap2::MmapOptions::new().map_mut(&*file)? };
                }
                if end > *len { map[*len..end].fill(value); }
                *len = end;
            }
        }
        Ok(())
    }
    fn into_vec(self) -> Vec<u8> {
        match self { Self::Owned(v) => v, Self::Mapped { map, len } | Self::Disk { map, len, .. } => map[..len].to_vec() }
    }
}

#[derive(Debug)]
struct ThinMachO {
    path: PathBuf,
    data: SigningBytes,
    cputype: i32,
    cpusubtype: i32,
    filetype: u32,
    ncmds: u32,
    sizeofcmds: u32,
    header_size: usize,
    code_signature_command_offset: Option<usize>,
    linkedit_command_offset: Option<usize>,
    header_pad_limit: usize,
    exec_segment: SegmentBounds,
}

#[derive(Clone, Copy, Debug, Default)]
struct SegmentBounds {
    base: u64,
    limit: u64,
}

impl ThinMachO {
    fn parse(path: &Path, data: SigningBytes) -> Result<Self> {
        ensure_len(path, &data, 28, "Mach-O header")?;

        let magic = LittleEndian::read_u32(&data[0..4]);
        let is_64 = match magic {
            MH_MAGIC => false,
            MH_MAGIC_64 => true,
            _ => {
                return Err(CodeSignError::macho(
                    path,
                    format!("unsupported Mach-O magic 0x{magic:08x}"),
                ));
            }
        };

        let header_size = if is_64 { 32 } else { 28 };
        ensure_len(path, &data, header_size, "Mach-O header")?;

        let cputype = LittleEndian::read_i32(&data[4..8]);
        let cpusubtype = LittleEndian::read_i32(&data[8..12]);
        let filetype = LittleEndian::read_u32(&data[12..16]);
        let ncmds = LittleEndian::read_u32(&data[16..20]);
        let sizeofcmds = LittleEndian::read_u32(&data[20..24]);
        let commands_end = checked_add(path, header_size, sizeofcmds as usize, "load commands")?;
        ensure_len(path, &data, commands_end, "load commands")?;

        let mut offset = header_size;
        let mut code_signature_command_offset = None;
        let mut linkedit_command_offset = None;
        let mut first_section_offset = None;
        let mut exec_segment = SegmentBounds::default();

        for _ in 0..ncmds {
            ensure_len(path, &data, offset + 8, "load command")?;
            let cmd = LittleEndian::read_u32(&data[offset..offset + 4]);
            let cmdsize = LittleEndian::read_u32(&data[offset + 4..offset + 8]) as usize;
            if cmdsize < 8 {
                return Err(CodeSignError::macho(
                    path,
                    "load command is smaller than 8 bytes",
                ));
            }
            let command_end = checked_add(path, offset, cmdsize, "load command")?;
            if command_end > commands_end {
                return Err(CodeSignError::macho(
                    path,
                    "load command extends beyond sizeofcmds",
                ));
            }

            match cmd {
                LC_SEGMENT => {
                    parse_segment_32(
                        path,
                        &data,
                        offset,
                        cmdsize,
                        &mut linkedit_command_offset,
                        &mut exec_segment,
                        &mut first_section_offset,
                    )?;
                }
                LC_SEGMENT_64 => {
                    parse_segment_64(
                        path,
                        &data,
                        offset,
                        cmdsize,
                        &mut linkedit_command_offset,
                        &mut exec_segment,
                        &mut first_section_offset,
                    )?;
                }
                LC_CODE_SIGNATURE => {
                    if cmdsize < LINKEDIT_DATA_COMMAND_SIZE {
                        return Err(CodeSignError::macho(path, "LC_CODE_SIGNATURE is too small"));
                    }
                    code_signature_command_offset = Some(offset);
                }
                _ => {}
            }

            offset = command_end;
        }

        let header_pad_limit = first_section_offset
            .filter(|offset| *offset > commands_end)
            .unwrap_or(data.len())
            .min(data.len());

        Ok(Self {
            path: path.to_path_buf(),
            data,
            cputype,
            cpusubtype,
            filetype,
            ncmds,
            sizeofcmds,
            header_size,
            code_signature_command_offset,
            linkedit_command_offset,
            header_pad_limit,
            exec_segment,
        })
    }

    fn is_executable(&self) -> bool {
        self.filetype == MH_EXECUTE
    }

    fn code_signature_offset(&self) -> Option<usize> {
        self.code_signature_command_offset
            .map(|offset| LittleEndian::read_u32(&self.data[offset + 8..offset + 12]) as usize)
    }

    fn reserve_code_signature(&mut self, signature_len: usize) -> Result<()> {
        if self.code_signature_command_offset.is_none() {
            self.install_code_signature_command(signature_len)?;
        }

        let command_offset = self
            .code_signature_command_offset
            .ok_or_else(|| CodeSignError::macho(&self.path, "missing LC_CODE_SIGNATURE"))?;
        let dataoff =
            LittleEndian::read_u32(&self.data[command_offset + 8..command_offset + 12]) as usize;
        let datasize =
            LittleEndian::read_u32(&self.data[command_offset + 12..command_offset + 16]) as usize;

        if datasize == 0 {
            return self.allocate_code_signature(command_offset, signature_len);
        }

        if signature_len <= datasize {
            self.zero_signature_region(dataoff, datasize)?;
            return Ok(());
        }

        let old_end = checked_add(&self.path, dataoff, datasize, "code signature")?;
        if old_end < self.data.len() {
            return Err(CodeSignError::macho(
                &self.path,
                "cannot grow a code signature that is not at the end of the Mach-O slice",
            ));
        }

        let linkedit_offset = self.linkedit_command_offset.ok_or_else(|| {
            CodeSignError::macho(&self.path, "missing __LINKEDIT segment for code signature")
        })?;

        let extra_file_size = signature_len - datasize;
        self.grow_linkedit_segment(linkedit_offset, extra_file_size)?;

        self.data.truncate(dataoff);
        self.data.resize(dataoff + signature_len, 0).map_err(|e| CodeSignError::io(&self.path, e))?;
        LittleEndian::write_u32(
            &mut self.data[command_offset + 8..command_offset + 12],
            dataoff.try_into().map_err(|_| {
                CodeSignError::macho(&self.path, "code signature offset exceeds u32")
            })?,
        );
        LittleEndian::write_u32(
            &mut self.data[command_offset + 12..command_offset + 16],
            signature_len
                .try_into()
                .map_err(|_| CodeSignError::macho(&self.path, "code signature size exceeds u32"))?,
        );

        Ok(())
    }

    fn install_code_signature_command(&mut self, signature_len: usize) -> Result<()> {
        let command_offset = self.header_size + self.sizeofcmds as usize;
        let command_end = command_offset + LINKEDIT_DATA_COMMAND_SIZE;

        if command_end > self.header_pad_limit {
            return Err(CodeSignError::NeedsCodeSignatureAllocation {
                path: self.path.clone(),
                signature_len,
            });
        }

        if command_end > self.data.len() {
            return Err(CodeSignError::macho(
                &self.path,
                "Mach-O ended before available load command padding",
            ));
        }

        if self.data[command_offset..command_end]
            .iter()
            .any(|byte| *byte != 0)
        {
            return Err(CodeSignError::NeedsCodeSignatureAllocation {
                path: self.path.clone(),
                signature_len,
            });
        }

        LittleEndian::write_u32(
            &mut self.data[command_offset..command_offset + 4],
            LC_CODE_SIGNATURE,
        );
        LittleEndian::write_u32(
            &mut self.data[command_offset + 4..command_offset + 8],
            LINKEDIT_DATA_COMMAND_SIZE as u32,
        );
        LittleEndian::write_u32(&mut self.data[command_offset + 8..command_offset + 12], 0);
        LittleEndian::write_u32(&mut self.data[command_offset + 12..command_offset + 16], 0);

        self.ncmds += 1;
        self.sizeofcmds += LINKEDIT_DATA_COMMAND_SIZE as u32;
        LittleEndian::write_u32(&mut self.data[16..20], self.ncmds);
        LittleEndian::write_u32(&mut self.data[20..24], self.sizeofcmds);
        self.code_signature_command_offset = Some(command_offset);

        Ok(())
    }

    fn allocate_code_signature(
        &mut self,
        command_offset: usize,
        signature_len: usize,
    ) -> Result<()> {
        let linkedit_offset = self.linkedit_command_offset.ok_or_else(|| {
            CodeSignError::macho(&self.path, "missing __LINKEDIT segment for code signature")
        })?;
        let linkedit_end = self.linkedit_file_end(linkedit_offset)?;
        if linkedit_end > self.data.len() {
            return Err(CodeSignError::macho(
                &self.path,
                "__LINKEDIT extends beyond the Mach-O slice",
            ));
        }

        let dataoff = align_to(linkedit_end, CODE_SIGNATURE_ALIGNMENT);
        let padding = dataoff - linkedit_end;
        self.resize_linkedit_for_new_signature(linkedit_offset, padding, signature_len)?;

        self.data.truncate(linkedit_end);
        self.data.resize(dataoff + signature_len, 0).map_err(|e| CodeSignError::io(&self.path, e))?;

        LittleEndian::write_u32(
            &mut self.data[command_offset + 8..command_offset + 12],
            dataoff.try_into().map_err(|_| {
                CodeSignError::macho(&self.path, "code signature offset exceeds u32")
            })?,
        );
        LittleEndian::write_u32(
            &mut self.data[command_offset + 12..command_offset + 16],
            signature_len
                .try_into()
                .map_err(|_| CodeSignError::macho(&self.path, "code signature size exceeds u32"))?,
        );

        Ok(())
    }

    fn write_code_signature(&mut self, signature: &[u8]) -> Result<()> {
        let command_offset = self
            .code_signature_command_offset
            .ok_or_else(|| CodeSignError::macho(&self.path, "missing LC_CODE_SIGNATURE"))?;
        let dataoff =
            LittleEndian::read_u32(&self.data[command_offset + 8..command_offset + 12]) as usize;
        let datasize =
            LittleEndian::read_u32(&self.data[command_offset + 12..command_offset + 16]) as usize;

        if signature.len() > datasize {
            return Err(CodeSignError::macho(
                &self.path,
                "encoded signature exceeded reserved LC_CODE_SIGNATURE size",
            ));
        }

        let end = checked_add(&self.path, dataoff, datasize, "code signature")?;
        ensure_len(&self.path, &self.data, end, "code signature")?;
        self.data[dataoff..dataoff + signature.len()].copy_from_slice(signature);
        self.data[dataoff + signature.len()..end].fill(0);
        Ok(())
    }

    fn zero_signature_region(&mut self, dataoff: usize, datasize: usize) -> Result<()> {
        let end = checked_add(&self.path, dataoff, datasize, "code signature")?;
        ensure_len(&self.path, &self.data, end, "code signature")?;
        self.data[dataoff..end].fill(0);
        Ok(())
    }

    fn grow_linkedit_segment(
        &mut self,
        command_offset: usize,
        extra_file_size: usize,
    ) -> Result<()> {
        let cmd = LittleEndian::read_u32(&self.data[command_offset..command_offset + 4]);
        match cmd {
            LC_SEGMENT => {
                let filesize_offset = command_offset + 36;
                let vmsize_offset = command_offset + 28;
                let filesize =
                    LittleEndian::read_u32(&self.data[filesize_offset..filesize_offset + 4])
                        as usize;
                let vmsize =
                    LittleEndian::read_u32(&self.data[vmsize_offset..vmsize_offset + 4]) as usize;
                let new_filesize =
                    checked_add(&self.path, filesize, extra_file_size, "__LINKEDIT filesize")?;
                let new_vmsize = vmsize.max(page_ceil(new_filesize));

                LittleEndian::write_u32(
                    &mut self.data[filesize_offset..filesize_offset + 4],
                    new_filesize.try_into().map_err(|_| {
                        CodeSignError::macho(&self.path, "__LINKEDIT filesize exceeds u32")
                    })?,
                );
                LittleEndian::write_u32(
                    &mut self.data[vmsize_offset..vmsize_offset + 4],
                    new_vmsize.try_into().map_err(|_| {
                        CodeSignError::macho(&self.path, "__LINKEDIT vmsize exceeds u32")
                    })?,
                );
            }
            LC_SEGMENT_64 => {
                let filesize_offset = command_offset + 48;
                let vmsize_offset = command_offset + 32;
                let filesize =
                    LittleEndian::read_u64(&self.data[filesize_offset..filesize_offset + 8]);
                let vmsize = LittleEndian::read_u64(&self.data[vmsize_offset..vmsize_offset + 8]);
                let extra_file_size = u64::try_from(extra_file_size).map_err(|_| {
                    CodeSignError::macho(&self.path, "__LINKEDIT growth exceeds u64")
                })?;
                let new_filesize = filesize.checked_add(extra_file_size).ok_or_else(|| {
                    CodeSignError::macho(&self.path, "__LINKEDIT filesize overflow")
                })?;
                let new_vmsize = vmsize.max(page_ceil_u64(new_filesize));

                LittleEndian::write_u64(
                    &mut self.data[filesize_offset..filesize_offset + 8],
                    new_filesize,
                );
                LittleEndian::write_u64(
                    &mut self.data[vmsize_offset..vmsize_offset + 8],
                    new_vmsize,
                );
            }
            _ => {
                return Err(CodeSignError::macho(
                    &self.path,
                    "__LINKEDIT command was not a segment command",
                ));
            }
        }

        Ok(())
    }

    fn linkedit_file_end(&self, command_offset: usize) -> Result<usize> {
        let cmd = LittleEndian::read_u32(&self.data[command_offset..command_offset + 4]);
        match cmd {
            LC_SEGMENT => {
                let fileoff =
                    LittleEndian::read_u32(&self.data[command_offset + 32..command_offset + 36])
                        as usize;
                let filesize =
                    LittleEndian::read_u32(&self.data[command_offset + 36..command_offset + 40])
                        as usize;
                checked_add(&self.path, fileoff, filesize, "__LINKEDIT end")
            }
            LC_SEGMENT_64 => {
                let fileoff =
                    LittleEndian::read_u64(&self.data[command_offset + 40..command_offset + 48]);
                let filesize =
                    LittleEndian::read_u64(&self.data[command_offset + 48..command_offset + 56]);
                let end = fileoff
                    .checked_add(filesize)
                    .ok_or_else(|| CodeSignError::macho(&self.path, "__LINKEDIT end overflow"))?;
                usize::try_from(end)
                    .map_err(|_| CodeSignError::macho(&self.path, "__LINKEDIT end exceeds usize"))
            }
            _ => Err(CodeSignError::macho(
                &self.path,
                "__LINKEDIT command was not a segment command",
            )),
        }
    }

    fn resize_linkedit_for_new_signature(
        &mut self,
        command_offset: usize,
        padding: usize,
        signature_len: usize,
    ) -> Result<()> {
        let extra_file_size = checked_add(
            &self.path,
            padding,
            signature_len,
            "__LINKEDIT code signature growth",
        )?;
        self.grow_linkedit_segment(command_offset, extra_file_size)
    }
}

#[derive(Debug)]
struct SignedThin {
    cputype: i32,
    cpusubtype: i32,
    data: SigningBytes,
}

#[derive(Clone, Debug)]
struct FatArch {
    offset: usize,
    size: usize,
    align: u32,
}

#[derive(Debug)]
struct SignedArch {
    cputype: i32,
    cpusubtype: i32,
    align: u32,
    data: Vec<u8>,
}

fn parse_fat_arches(path: &Path, data: &[u8]) -> Result<Option<Vec<FatArch>>> {
    ensure_len(path, data, 4, "Mach-O magic")?;
    let magic = BigEndian::read_u32(&data[..4]);
    let (wide, big) = match magic {
        0xcafebabe => (false, true), 0xbebafeca => (false, false),
        0xcafebabf => (true, true), 0xbfbafeca => (true, false),
        _ => return Ok(None),
    };
    let read32 = |at: usize| -> Result<u32> {
        ensure_len(path, data, checked_add(path, at, 4, "FAT word")?, "FAT word")?;
        Ok(if big {BigEndian::read_u32(&data[at..at+4])} else {LittleEndian::read_u32(&data[at..at+4])})
    };
    let read_offset = |at: usize| -> Result<usize> {
        if !wide {return Ok(read32(at)? as usize)}
        ensure_len(path, data, checked_add(path, at, 8, "FAT64 word")?, "FAT64 word")?;
        let n = if big {BigEndian::read_u64(&data[at..at+8])} else {LittleEndian::read_u64(&data[at..at+8])};
        usize::try_from(n).map_err(|_| CodeSignError::macho(path,"FAT64 offset exceeds address space"))
    };
    let count = read32(4)? as usize;
    if count == 0 || count > 128 {return Err(CodeSignError::macho(path,"invalid FAT architecture count"))}
    let stride = if wide {32} else {20};
    let end = checked_add(path,8,checked_mul(path,count,stride,"FAT table")?,"FAT table")?;
    ensure_len(path,data,end,"FAT table")?;
    let mut arches: Vec<FatArch> = Vec::new();
    for i in 0..count {
        let at=8+i*stride;
        let off=read_offset(at+8)?;
        let size=read_offset(at+if wide {16} else {12})?;
        let align=read32(at+if wide {24} else {16})?;
        let stop=checked_add(path,off,size,"FAT slice")?;
        // Bound alignment before allocation, and reject overlap/table aliases.
        if align > 20 || off < end || size < 28 || stop > data.len()
            || off % (1usize << align) != 0
            || arches.iter().any(|a| off < a.offset+a.size && stop > a.offset)
            || (wide && read32(at+28)? != 0) {
            return Err(CodeSignError::macho(path,"invalid FAT slice bounds/alignment"));
        }
        arches.push(FatArch {offset:off,size,align});
    }
    Ok(Some(arches))
}

fn rebuild_fat(path: &Path, arches: &[SignedArch]) -> Result<Vec<u8>> {
    let table_len = checked_mul(path, arches.len(), FAT_ARCH_SIZE, "fat architecture table")?;
    let mut records = Vec::with_capacity(arches.len());
    let mut cursor = FAT_HEADER_SIZE + table_len;

    for arch in arches {
        let alignment = arch_alignment(path, arch.align)?;
        cursor = align_to(cursor, alignment);
        records.push((cursor, arch));
        cursor = checked_add(path, cursor, arch.data.len(), "fat Mach-O data")?;
    }

    if cursor > u32::MAX as usize {
        return Err(CodeSignError::macho(
            path,
            "fat Mach-O exceeds 32-bit offsets",
        ));
    }

    let mut out = vec![0; FAT_HEADER_SIZE + table_len];
    BigEndian::write_u32(&mut out[0..4], FAT_MAGIC);
    BigEndian::write_u32(&mut out[4..8], arches.len() as u32);

    for (index, (offset, arch)) in records.iter().enumerate() {
        let record_offset = FAT_HEADER_SIZE + index * FAT_ARCH_SIZE;
        BigEndian::write_i32(&mut out[record_offset..record_offset + 4], arch.cputype);
        BigEndian::write_i32(
            &mut out[record_offset + 4..record_offset + 8],
            arch.cpusubtype,
        );
        BigEndian::write_u32(
            &mut out[record_offset + 8..record_offset + 12],
            *offset as u32,
        );
        BigEndian::write_u32(
            &mut out[record_offset + 12..record_offset + 16],
            arch.data.len() as u32,
        );
        BigEndian::write_u32(&mut out[record_offset + 16..record_offset + 20], arch.align);
    }

    for (offset, arch) in records {
        out.resize(offset, 0);
        out.extend_from_slice(&arch.data);
    }

    Ok(out)
}

fn parse_segment_32(
    path: &Path,
    data: &[u8],
    offset: usize,
    cmdsize: usize,
    linkedit_command_offset: &mut Option<usize>,
    exec_segment: &mut SegmentBounds,
    first_section_offset: &mut Option<usize>,
) -> Result<()> {
    if cmdsize < 56 {
        return Err(CodeSignError::macho(path, "LC_SEGMENT is too small"));
    }

    let name = segment_name(&data[offset + 8..offset + 24]);
    let fileoff = LittleEndian::read_u32(&data[offset + 32..offset + 36]) as u64;
    let filesize = LittleEndian::read_u32(&data[offset + 36..offset + 40]) as u64;
    let nsects = LittleEndian::read_u32(&data[offset + 48..offset + 52]) as usize;
    if name == "__TEXT" {
        exec_segment.base = fileoff;
        exec_segment.limit = fileoff + filesize;
    } else if name == "__LINKEDIT" {
        *linkedit_command_offset = Some(offset);
    }

    let sections_offset = offset + 56;
    let sections_size = checked_mul(path, nsects, 68, "LC_SEGMENT sections")?;
    if sections_offset + sections_size > offset + cmdsize {
        return Err(CodeSignError::macho(
            path,
            "LC_SEGMENT sections exceed cmdsize",
        ));
    }

    if nsects == 0 {
        if fileoff != 0 && filesize != 0 {
            record_first_section_offset(first_section_offset, fileoff as usize);
        }
    } else {
        for index in 0..nsects {
            let section_offset = sections_offset + index * 68;
            let size = LittleEndian::read_u32(&data[section_offset + 36..section_offset + 40]);
            let file_offset =
                LittleEndian::read_u32(&data[section_offset + 40..section_offset + 44]) as usize;
            let flags = LittleEndian::read_u32(&data[section_offset + 56..section_offset + 60]);
            if section_has_file_contents(size as u64, flags) {
                record_first_section_offset(first_section_offset, file_offset);
            }
        }
    }

    Ok(())
}

fn parse_segment_64(
    path: &Path,
    data: &[u8],
    offset: usize,
    cmdsize: usize,
    linkedit_command_offset: &mut Option<usize>,
    exec_segment: &mut SegmentBounds,
    first_section_offset: &mut Option<usize>,
) -> Result<()> {
    if cmdsize < 72 {
        return Err(CodeSignError::macho(path, "LC_SEGMENT_64 is too small"));
    }

    let name = segment_name(&data[offset + 8..offset + 24]);
    let fileoff = LittleEndian::read_u64(&data[offset + 40..offset + 48]);
    let filesize = LittleEndian::read_u64(&data[offset + 48..offset + 56]);
    let nsects = LittleEndian::read_u32(&data[offset + 64..offset + 68]) as usize;

    if name == "__TEXT" {
        exec_segment.base = fileoff;
        exec_segment.limit = fileoff + filesize;
    } else if name == "__LINKEDIT" {
        *linkedit_command_offset = Some(offset);
    }

    let sections_offset = offset + 72;
    let sections_size = checked_mul(path, nsects, 80, "LC_SEGMENT_64 sections")?;
    if sections_offset + sections_size > offset + cmdsize {
        return Err(CodeSignError::macho(
            path,
            "LC_SEGMENT_64 sections exceed cmdsize",
        ));
    }

    if nsects == 0 {
        if fileoff != 0 && filesize != 0 {
            record_first_section_offset(
                first_section_offset,
                usize::try_from(fileoff)
                    .map_err(|_| CodeSignError::macho(path, "segment file offset exceeds usize"))?,
            );
        }
    } else {
        for index in 0..nsects {
            let section_offset = sections_offset + index * 80;
            let size = LittleEndian::read_u64(&data[section_offset + 40..section_offset + 48]);
            let file_offset =
                LittleEndian::read_u32(&data[section_offset + 48..section_offset + 52]) as usize;
            let flags = LittleEndian::read_u32(&data[section_offset + 68..section_offset + 72]);
            if section_has_file_contents(size, flags) {
                record_first_section_offset(first_section_offset, file_offset);
            }
        }
    }

    Ok(())
}

fn section_has_file_contents(size: u64, flags: u32) -> bool {
    let section_type = flags & SECTION_TYPE;
    size != 0 && section_type != S_ZEROFILL && section_type != S_THREAD_LOCAL_ZEROFILL
}

fn record_first_section_offset(first_section_offset: &mut Option<usize>, file_offset: usize) {
    if file_offset == 0 {
        return;
    }

    match first_section_offset {
        Some(existing) if *existing <= file_offset => {}
        _ => *first_section_offset = Some(file_offset),
    }
}

fn segment_name(bytes: &[u8]) -> &str {
    let end = bytes
        .iter()
        .position(|byte| *byte == 0)
        .unwrap_or(bytes.len());
    std::str::from_utf8(&bytes[..end]).unwrap_or("")
}

fn ensure_len(path: &Path, data: &[u8], required: usize, what: &str) -> Result<()> {
    if data.len() < required {
        return Err(CodeSignError::macho(
            path,
            format!(
                "{what} requires {required} bytes, file only has {}",
                data.len()
            ),
        ));
    }
    Ok(())
}

fn checked_add(path: &Path, a: usize, b: usize, what: &str) -> Result<usize> {
    a.checked_add(b)
        .ok_or_else(|| CodeSignError::macho(path, format!("{what} offset overflow")))
}

fn checked_mul(path: &Path, a: usize, b: usize, what: &str) -> Result<usize> {
    a.checked_mul(b)
        .ok_or_else(|| CodeSignError::macho(path, format!("{what} size overflow")))
}

fn page_ceil(value: usize) -> usize {
    align_to(value, PAGE_SIZE)
}

fn page_ceil_u64(value: u64) -> u64 {
    let alignment = PAGE_SIZE as u64;
    value.saturating_add(alignment - 1) & !(alignment - 1)
}

fn align_to(value: usize, alignment: usize) -> usize {
    debug_assert!(alignment.is_power_of_two());
    (value + alignment - 1) & !(alignment - 1)
}

fn arch_alignment(path: &Path, align: u32) -> Result<usize> {
    1usize
        .checked_shl(align)
        .filter(|alignment| *alignment > 0)
        .ok_or_else(|| CodeSignError::macho(path, format!("invalid fat arch alignment {align}")))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::signature::{CSMAGIC_EMBEDDED_SIGNATURE, CmsSigningRequest};

    const CPU_TYPE_ARM64_TEST: i32 = 0x0100_000c;

    struct TestCmsSigner;

    impl CmsSigner for TestCmsSigner {
        fn sign(&self, _: CmsSigningRequest<'_>) -> Result<Vec<u8>> {
            Ok(vec![0x30, 0x00])
        }
    }

    fn encrypted_embedded(filetype: u32) -> Vec<u8> {
        let mut d = minimal_macho_with_empty_signature();
        LittleEndian::write_u32(&mut d[12..16], filetype);
        LittleEndian::write_u32(&mut d[8..12], 2); // arm64e
        LittleEndian::write_u32(&mut d[16..20], 4);
        LittleEndian::write_u32(&mut d[20..24], 184);
        let at=32+72+72+16;
        for (delta,n) in [(0,0x2c),(4,24),(8,256),(12,128),(16,1)] {
            LittleEndian::write_u32(&mut d[at+delta..at+delta+4],n);
        }
        d[256..384].fill(0xa7);
        d
    }
    #[test]
    fn encrypted_framework_and_appex_sign_without_decrypting_or_changing_cryptid() {
        for (name,kind) in [("Frameworks/F.framework/F",6),("PlugIns/E.appex/E",2)] {
            let d=encrypted_embedded(kind);
            let ent=Dictionary::new();
            let signer=TestCmsSigner;
            let config=MachOSigningConfig::new("com.test.embedded","TEAM",&ent,Some(&signer));
            let out=sign_macho_data(Path::new(name),&d,&config).unwrap();
            assert_eq!(&out[256..384],&d[256..384]);
            assert_eq!(&out[192..216],&d[192..216]); // whole encryption command
            assert_eq!(LittleEndian::read_u32(&out[208..212]),1);
            assert_eq!(LittleEndian::read_u32(&out[8..12]),2);
        }
    }
    #[test]
    fn encrypted_fat_all_headers_sign_and_preserve_slice_ciphertext() {
        for wide in [false,true] { for big in [false,true] {
            let thin=encrypted_embedded(6);
            let mut d=vec![0;4096+thin.len()];
            let magic: u32=if wide {0xcafebabf} else {0xcafebabe};
            let put=|d:&mut [u8],at:usize,n:u32| {
                d[at..at+4].copy_from_slice(&if big {n.to_be_bytes()} else {n.to_le_bytes()});
            };
            put(&mut d,0,magic);put(&mut d,4,1);
            put(&mut d,8,0x100000c);put(&mut d,12,2);
            if wide {
                d[16..24].copy_from_slice(&if big {4096u64.to_be_bytes()} else {4096u64.to_le_bytes()});
                d[24..32].copy_from_slice(&if big {(thin.len() as u64).to_be_bytes()} else {(thin.len() as u64).to_le_bytes()});
                put(&mut d,32,12);
            } else {put(&mut d,16,4096);put(&mut d,20,thin.len() as u32);put(&mut d,24,12);}
            d[4096..].copy_from_slice(&thin);
            let ent=Dictionary::new();
            let config=MachOSigningConfig::new("com.test.fat","TEAM",&ent,None);
            let out=sign_macho_data(Path::new("Frameworks/F.framework/F"),&d,&config).unwrap();
            let arches=parse_fat_arches(Path::new("F"),&out).unwrap().unwrap();
            let off=arches[0].offset;
            assert_eq!(&out[off+256..off+384],&thin[256..384]);
            assert_eq!(LittleEndian::read_u32(&out[off+208..off+212]),1);
        }}
    }

    #[test]
    #[ignore = "explicit 128 MiB release-mode Linux host timing, not iOS"]
    fn profile62_mapped_vs_owned_file_signing() {
        use std::time::Instant;
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("Executable");
        let limit = 128usize << 20;
        let mut seed = minimal_macho_with_empty_signature();
        seed.resize(limit, 0);
        write_segment_64(&mut seed, 32, "__TEXT", 0, limit as u64);
        write_segment_64(&mut seed, 104, "__LINKEDIT", limit as u64, 0);
        LittleEndian::write_u32(&mut seed[184..188], limit as u32);
        let ent = Dictionary::new();
        let config = MachOSigningConfig::new("com.test.timing62", "TEAM", &ent, None);
        let seed = sign_macho_data(&path, &seed, &config).unwrap();
        for round in 0..3 {
            fs::write(&path, &seed).unwrap();
            let mapped = read_file_bytes(&path).unwrap();
            let start = Instant::now();
            let old = sign_macho_owned(&path, mapped.as_slice().to_vec(), &config).unwrap();
            write_signed_file(&path, &old).unwrap();
            let old_ms = start.elapsed().as_secs_f64() * 1000.0;
            drop(mapped);
            fs::write(&path, &seed).unwrap();
            let start = Instant::now();
            sign_macho_file(&path, &config).unwrap();
            let new_ms = start.elapsed().as_secs_f64() * 1000.0;
            assert_eq!(fs::read(&path).unwrap(), old);
            println!("sign62 host_linux=true round={} bytes={} owned_ms={:.3} mapped_ms={:.3} exact_output_parity=true", round, seed.len(), old_ms, new_ms);
        }
    }

    #[test]
    fn mapped62_resign_matches_owned_without_materializing_executable() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("Executable");
        let ent = Dictionary::new();
        let config = MachOSigningConfig::new("com.test.cow", "TEAM", &ent, None);
        let original = sign_macho_data(&path, &minimal_macho_with_empty_signature(), &config).unwrap();
        fs::write(&path, &original).unwrap();
        let file = fs::File::open(&path).unwrap();
        let map = unsafe { memmap2::MmapOptions::new().map_copy(&file).unwrap() };
        let signed = sign_thin_storage(&path, SigningBytes::Mapped { map, len: original.len() }, &config).unwrap();
        assert!(matches!(&signed.data, SigningBytes::Mapped { .. }), "existing signature must remain mapped");
        let expected = sign_macho_data(&path, &original, &config).unwrap();
        assert_eq!(&*signed.data, expected.as_slice());
        assert_eq!(fs::read(&path).unwrap(), original, "private changes must not touch source");
        // The mapping stays live across replacement: never truncate its inode.
        write_signed_file(&path, &signed.data).unwrap();
        assert_eq!(&*signed.data, fs::read(&path).unwrap());
        assert_eq!(take_signed_write_crc(&path), Some((expected.len() as u64, crc32fast::hash(&expected))));
    }

    #[test]
    fn mapped62_signature_growth_is_disk_backed_and_file_path_matches() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("Executable");
        let original = minimal_macho_with_empty_signature();
        fs::write(&path, &original).unwrap();
        let ent = Dictionary::new();
        let config = MachOSigningConfig::new("com.test.growth", "TEAM", &ent, None);
        let file = fs::File::open(&path).unwrap();
        let map = unsafe { memmap2::MmapOptions::new().map_copy(&file).unwrap() };
        let signed = sign_thin_storage(&path, SigningBytes::Mapped { map, len: original.len() }, &config).unwrap();
        assert!(matches!(&signed.data, SigningBytes::Disk { .. }));
        assert_eq!(fs::read(&path).unwrap(), original);
        let expected = sign_macho_data(&path, &original, &config).unwrap();
        assert_eq!(&*signed.data, expected.as_slice());
        #[cfg(unix)] {
            use std::os::unix::fs::PermissionsExt;
            fs::set_permissions(&path, fs::Permissions::from_mode(0o750)).unwrap();
        }
        sign_macho_file(&path, &config).unwrap();
        assert_eq!(fs::read(&path).unwrap(), expected);
        #[cfg(unix)] {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(fs::metadata(&path).unwrap().permissions().mode() & 0o777, 0o750);
        }
    }

    #[test]
    fn mapped62_failed_sign_keeps_original_bytes_and_no_hint() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("Executable");
        let original = minimal_macho_without_signature(0);
        fs::write(&path, &original).unwrap();
        let ent = Dictionary::new();
        let config = MachOSigningConfig::new("com.test.failure", "TEAM", &ent, None);
        assert!(sign_macho_file(&path, &config).is_err());
        assert_eq!(fs::read(&path).unwrap(), original);
        assert_eq!(take_signed_write_crc(&path), None);
    }

    #[test]
    fn signs_thin_macho_by_growing_existing_code_signature() {
        let macho = minimal_macho_with_empty_signature();
        let entitlements = Dictionary::new();
        let config = MachOSigningConfig::new("com.example.test", "TEAMID", &entitlements, None);

        let signed = sign_macho_data(Path::new("TestBinary"), &macho, &config).unwrap();

        let code_sig_cmd = 32 + 72 + 72;
        let dataoff = LittleEndian::read_u32(&signed[code_sig_cmd + 8..code_sig_cmd + 12]) as usize;
        let datasize =
            LittleEndian::read_u32(&signed[code_sig_cmd + 12..code_sig_cmd + 16]) as usize;

        assert!(datasize > 0);
        assert_eq!(signed.len(), dataoff + datasize);
        assert_eq!(
            BigEndian::read_u32(&signed[dataoff..dataoff + 4]),
            CSMAGIC_EMBEDDED_SIGNATURE
        );
    }

    #[test]
    fn signature_growth_keeps_linkedit_vmsize_large_enough() {
        let mut macho = minimal_macho_with_empty_signature();
        let linkedit_cmd = 32 + 72;
        let code_sig_cmd = linkedit_cmd + 72;
        let linkedit_fileoff = 512usize;
        let old_signature_size = 1usize;
        let dataoff = linkedit_fileoff + PAGE_SIZE - old_signature_size;

        macho.resize(dataoff + old_signature_size, 0);
        write_segment_64(
            &mut macho,
            linkedit_cmd,
            "__LINKEDIT",
            linkedit_fileoff as u64,
            PAGE_SIZE as u64,
        );
        LittleEndian::write_u32(
            &mut macho[code_sig_cmd + 8..code_sig_cmd + 12],
            dataoff as u32,
        );
        LittleEndian::write_u32(
            &mut macho[code_sig_cmd + 12..code_sig_cmd + 16],
            old_signature_size as u32,
        );

        let entitlements = Dictionary::new();
        let config = MachOSigningConfig::new("com.example.test", "TEAMID", &entitlements, None);
        let signed = sign_macho_data(Path::new("PageBoundaryBinary"), &macho, &config).unwrap();

        let filesize = LittleEndian::read_u64(&signed[linkedit_cmd + 48..linkedit_cmd + 56]);
        let vmsize = LittleEndian::read_u64(&signed[linkedit_cmd + 32..linkedit_cmd + 40]);

        assert!(filesize > PAGE_SIZE as u64);
        assert!(vmsize >= filesize);
        assert_eq!(vmsize, page_ceil_u64(filesize));
    }

    #[test]
    fn cms_reservation_is_zero_padding_after_superblob() {
        let macho = minimal_macho_with_empty_signature();
        let entitlements = Dictionary::new();
        let signer = TestCmsSigner;
        let mut config =
            MachOSigningConfig::new("com.example.test", "TEAMID", &entitlements, Some(&signer));
        config.cms_blob_reservation = 1024;

        let signed = sign_macho_data(Path::new("TestBinary"), &macho, &config).unwrap();
        let code_sig_cmd = 32 + 72 + 72;
        let dataoff = LittleEndian::read_u32(&signed[code_sig_cmd + 8..code_sig_cmd + 12]) as usize;
        let datasize =
            LittleEndian::read_u32(&signed[code_sig_cmd + 12..code_sig_cmd + 16]) as usize;
        let superblob_len = BigEndian::read_u32(&signed[dataoff + 4..dataoff + 8]) as usize;

        assert!(superblob_len < datasize);
        assert!(
            signed[dataoff + superblob_len..dataoff + datasize]
                .iter()
                .all(|byte| *byte == 0)
        );
    }

    #[test]
    fn allocates_code_signature_command_when_headerpad_exists() {
        let macho = minimal_macho_without_signature(128);
        let entitlements = Dictionary::new();
        let config = MachOSigningConfig::new("com.example.test", "TEAMID", &entitlements, None);

        let signed = sign_macho_data(Path::new("HeaderPaddedBinary"), &macho, &config).unwrap();

        let code_sig_cmd = 32 + 152 + 72;
        assert_eq!(
            LittleEndian::read_u32(&signed[code_sig_cmd..code_sig_cmd + 4]),
            LC_CODE_SIGNATURE
        );

        let dataoff = LittleEndian::read_u32(&signed[code_sig_cmd + 8..code_sig_cmd + 12]) as usize;
        let datasize =
            LittleEndian::read_u32(&signed[code_sig_cmd + 12..code_sig_cmd + 16]) as usize;
        let linkedit_cmd = 32 + 152;
        let linkedit_filesize =
            LittleEndian::read_u64(&signed[linkedit_cmd + 48..linkedit_cmd + 56]);

        assert_eq!(dataoff % CODE_SIGNATURE_ALIGNMENT, 0);
        assert!(datasize > 0);
        assert_eq!(signed.len(), dataoff + datasize);
        assert_eq!(linkedit_filesize as usize, signed.len() - 512);
        assert_eq!(
            BigEndian::read_u32(&signed[dataoff..dataoff + 4]),
            CSMAGIC_EMBEDDED_SIGNATURE
        );
    }

    #[test]
    fn refuses_to_add_code_signature_command_without_headerpad() {
        let macho = minimal_macho_without_signature(0);
        let entitlements = Dictionary::new();
        let config = MachOSigningConfig::new("com.example.test", "TEAMID", &entitlements, None);

        let err = sign_macho_data(Path::new("TightBinary"), &macho, &config).unwrap_err();

        assert!(matches!(
            err,
            CodeSignError::NeedsCodeSignatureAllocation { .. }
        ));
    }

    fn minimal_macho_with_empty_signature() -> Vec<u8> {
        let sizeofcmds = 72 + 72 + 16;
        let dataoff = 512usize;
        let mut data = vec![0; dataoff];

        LittleEndian::write_u32(&mut data[0..4], MH_MAGIC_64);
        LittleEndian::write_i32(&mut data[4..8], CPU_TYPE_ARM64_TEST);
        LittleEndian::write_i32(&mut data[8..12], 0);
        LittleEndian::write_u32(&mut data[12..16], MH_EXECUTE);
        LittleEndian::write_u32(&mut data[16..20], 3);
        LittleEndian::write_u32(&mut data[20..24], sizeofcmds as u32);

        write_segment_64(&mut data, 32, "__TEXT", 0, dataoff as u64);
        write_segment_64(&mut data, 32 + 72, "__LINKEDIT", dataoff as u64, 0);

        let code_sig_cmd = 32 + 72 + 72;
        LittleEndian::write_u32(&mut data[code_sig_cmd..code_sig_cmd + 4], LC_CODE_SIGNATURE);
        LittleEndian::write_u32(
            &mut data[code_sig_cmd + 4..code_sig_cmd + 8],
            LINKEDIT_DATA_COMMAND_SIZE as u32,
        );
        LittleEndian::write_u32(
            &mut data[code_sig_cmd + 8..code_sig_cmd + 12],
            dataoff as u32,
        );
        LittleEndian::write_u32(&mut data[code_sig_cmd + 12..code_sig_cmd + 16], 0);

        data
    }

    fn minimal_macho_without_signature(headerpad: usize) -> Vec<u8> {
        let sizeofcmds = 152 + 72;
        let content_offset = 32 + sizeofcmds + headerpad;
        let linkedit_offset = 512usize;
        let mut data = vec![0; linkedit_offset + 33];

        LittleEndian::write_u32(&mut data[0..4], MH_MAGIC_64);
        LittleEndian::write_i32(&mut data[4..8], CPU_TYPE_ARM64_TEST);
        LittleEndian::write_i32(&mut data[8..12], 0);
        LittleEndian::write_u32(&mut data[12..16], MH_EXECUTE);
        LittleEndian::write_u32(&mut data[16..20], 2);
        LittleEndian::write_u32(&mut data[20..24], sizeofcmds as u32);

        write_segment_64_with_section(
            &mut data,
            32,
            "__TEXT",
            0,
            linkedit_offset as u64,
            content_offset as u32,
            1,
        );
        write_segment_64(
            &mut data,
            32 + 152,
            "__LINKEDIT",
            linkedit_offset as u64,
            33,
        );

        data[content_offset] = 0xaa;
        data[linkedit_offset] = 0xbb;
        data
    }

    fn write_segment_64(data: &mut [u8], offset: usize, name: &str, fileoff: u64, filesize: u64) {
        LittleEndian::write_u32(&mut data[offset..offset + 4], LC_SEGMENT_64);
        LittleEndian::write_u32(&mut data[offset + 4..offset + 8], 72);
        data[offset + 8..offset + 8 + name.len()].copy_from_slice(name.as_bytes());
        LittleEndian::write_u64(&mut data[offset + 24..offset + 32], 0);
        LittleEndian::write_u64(
            &mut data[offset + 32..offset + 40],
            page_ceil(filesize as usize) as u64,
        );
        LittleEndian::write_u64(&mut data[offset + 40..offset + 48], fileoff);
        LittleEndian::write_u64(&mut data[offset + 48..offset + 56], filesize);
        LittleEndian::write_u32(&mut data[offset + 64..offset + 68], 0);
    }

    fn write_segment_64_with_section(
        data: &mut [u8],
        offset: usize,
        name: &str,
        fileoff: u64,
        filesize: u64,
        section_offset: u32,
        section_size: u64,
    ) {
        LittleEndian::write_u32(&mut data[offset..offset + 4], LC_SEGMENT_64);
        LittleEndian::write_u32(&mut data[offset + 4..offset + 8], 152);
        data[offset + 8..offset + 8 + name.len()].copy_from_slice(name.as_bytes());
        LittleEndian::write_u64(&mut data[offset + 24..offset + 32], 0);
        LittleEndian::write_u64(
            &mut data[offset + 32..offset + 40],
            page_ceil(filesize as usize) as u64,
        );
        LittleEndian::write_u64(&mut data[offset + 40..offset + 48], fileoff);
        LittleEndian::write_u64(&mut data[offset + 48..offset + 56], filesize);
        LittleEndian::write_u32(&mut data[offset + 64..offset + 68], 1);

        let section = offset + 72;
        LittleEndian::write_u64(&mut data[section + 32..section + 40], 0);
        LittleEndian::write_u64(&mut data[section + 40..section + 48], section_size);
        LittleEndian::write_u32(&mut data[section + 48..section + 52], section_offset);
        LittleEndian::write_u32(&mut data[section + 68..section + 72], 0);
    }

    #[test]
    fn large_signing_gate_caps_concurrent_holders_at_two() {
        // Six threads race for large-signing permits. The gate must never let
        // more than two hold one at once, and it must still let all six
        // through (permits are released and reused). (#58, audit s-2)
        use std::sync::atomic::{AtomicUsize, Ordering};
        use std::sync::Arc;
        let current = Arc::new(AtomicUsize::new(0));
        let peak = Arc::new(AtomicUsize::new(0));
        let start = Arc::new(std::sync::Barrier::new(6));
        let begun = std::time::Instant::now();
        let mut handles = Vec::new();
        for _ in 0..6 {
            let current = Arc::clone(&current);
            let peak = Arc::clone(&peak);
            let start = Arc::clone(&start);
            handles.push(std::thread::spawn(move || {
                start.wait();
                let _permit = LargeSigningPermit::acquire();
                let held = current.fetch_add(1, Ordering::SeqCst) + 1;
                peak.fetch_max(held, Ordering::SeqCst);
                std::thread::sleep(std::time::Duration::from_millis(50));
                current.fetch_sub(1, Ordering::SeqCst);
            }));
        }
        for h in handles {
            h.join().unwrap();
        }
        assert!(peak.load(Ordering::SeqCst) <= MAX_CONCURRENT_LARGE_SIGNS);
        // Three sequential rounds of 50 ms: if the gate let all six through
        // at once, the whole test would take ~50 ms.
        assert!(begun.elapsed() >= std::time::Duration::from_millis(100));
    }

    #[test]
    fn fat_file_disk_pipeline_matches_owned_signing() {
        let thin = encrypted_embedded(6);
        let mut bytes = vec![0; 4096 + thin.len()];
        BigEndian::write_u32(&mut bytes[0..4], FAT_MAGIC);
        BigEndian::write_u32(&mut bytes[4..8], 1);
        BigEndian::write_u32(&mut bytes[8..12], 0x100000c);
        BigEndian::write_u32(&mut bytes[12..16], 2);
        BigEndian::write_u32(&mut bytes[16..20], 4096);
        BigEndian::write_u32(&mut bytes[20..24], thin.len() as u32);
        BigEndian::write_u32(&mut bytes[24..28], 12);
        bytes[4096..].copy_from_slice(&thin);
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("Fat");
        fs::write(&path, &bytes).unwrap();
        let ent = Dictionary::new();
        let config = MachOSigningConfig::new("com.test.fatdisk", "TEAM", &ent, None);
        let expected = sign_macho_data(&path, &bytes, &config).unwrap();
        sign_macho_file(&path, &config).unwrap();
        assert_eq!(fs::read(&path).unwrap(), expected);
    }

    #[test]
    fn large_signing_threshold_boundary() {
        assert!(!needs_large_signing_permit(0));
        assert!(!needs_large_signing_permit(LARGE_SIGN_THRESHOLD));
        assert!(needs_large_signing_permit(LARGE_SIGN_THRESHOLD + 1));
    }

    #[test]
    fn sign_macho_file_large_non_macho_takes_the_mmap_path() {
        // A >32 MiB file exercises the large-file permit + mmap read path;
        // it must fail as a Mach-O parse error, never an I/O error. (#58)
        let dir = std::env::temp_dir().join(format!("mirsa-large-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let path = dir.join("big");
        fs::File::create(&path).unwrap().set_len(LARGE_SIGN_THRESHOLD + 1024).unwrap();
        let ent = Dictionary::new();
        let config = MachOSigningConfig::new("com.test.big", "TEAM", &ent, None);
        let err = sign_macho_file(&path, &config).unwrap_err();
        assert!(
            !matches!(err, CodeSignError::Io { .. }),
            "large file read failed as I/O: {err}"
        );
        fs::remove_dir_all(&dir).unwrap();
    }
}


#[cfg(test)]
mod signed_write_crc_tests {
    use super::*;
    #[test]
    fn crc_covers_actual_written_chunks_and_hint_is_consumed_once() {
        let path = std::env::temp_dir().join(format!("mirsa-signed-crc-{}", std::process::id()));
        fs::write(&path, b"old bytes").unwrap();
        let bytes = vec![0x3c; (2 << 20) + 17];
        write_signed_file(&path, &bytes).unwrap();
        assert_eq!(fs::read(&path).unwrap(), bytes);
        assert_eq!(take_signed_write_crc(&path), Some((bytes.len() as u64, crc32fast::hash(&bytes))));
        assert_eq!(take_signed_write_crc(&path), None);
    }
}
