// MirsaMultitaskPrewarm.m — Mirsa Multitask: get the next container app ready to load.
//
// Written from scratch for Mirsa. Read-only. Given a container *bundle* (the signed
// program Mirsa installed, never its data folder) it:
//   * fingerprints the executable and Info.plist (size, mtime, inode, device) so a
//     cached validation is never reused across a change;
//   * checks the Mach-O the loader will open: thin arm64, an LC_MAIN entry point and
//     an LC_CODE_SIGNATURE;
//   * asks the kernel to read the executable and the bundle's embedded frameworks
//     ahead (F_RDADVISE), so the next process's dlopen finds them in the page cache;
//   * optionally registers the executable's code signature with the kernel
//     (F_ADDFILESIGS_RETURN, what dyld itself does on load). The kernel keeps it on the
//     file, so the next process's load does not validate it again.
// It never maps, dlopens or runs any of the app's code, never writes, never follows a
// symlink, and makes no network call.
#import <Foundation/Foundation.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#include <string.h>
#include <limits.h>
#include <mach-o/loader.h>

enum {
    MTFactStatus = 0, MTFactExeSize, MTFactExeMTime, MTFactExeInode, MTFactExeDevice,
    MTFactInfoSize, MTFactInfoMTime, MTFactEntryOffset, MTFactHasSignature,
    MTFactWarmedFiles, MTFactWarmedBytes, MTFactSignatureAttached, MTFactCount
};

/// Flags for MirsaMultitaskPrewarmBundle.
enum { MTPrewarmReadAhead = 1, MTPrewarmAttachSignature = 2 };

static const int MTMaxFiles = 24;
static const long long MTMaxBytes = 768LL * 1024 * 1024;

static int64_t MTNanoseconds(struct timespec ts) { return (int64_t)ts.tv_sec * 1000000000LL + ts.tv_nsec; }

/// lstat says: a regular file (not a link) under the size cap.
static BOOL MTRegularFile(NSString *path, struct stat *out) {
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) != 0) return NO;
    if (!S_ISREG(st.st_mode)) return NO;
    if (out) *out = st;
    return YES;
}

static BOOL MTDirectory(NSString *path) {
    struct stat st;
    return lstat(path.fileSystemRepresentation, &st) == 0 && S_ISDIR(st.st_mode);
}

/// Read-ahead hint for one file. Returns the bytes hinted (0 on failure).
static long long MTReadAhead(NSString *path, long long budget) {
    if (budget <= 0) return 0;
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return 0;
    struct stat st;
    long long hinted = 0;
    if (fstat(fd, &st) == 0 && S_ISREG(st.st_mode) && st.st_size > 0) {
        long long length = st.st_size < budget ? st.st_size : budget;
        if (length > INT_MAX) length = INT_MAX;
        struct radvisory advice = { .ra_offset = 0, .ra_count = (int)length };
        if (fcntl(fd, F_RDADVISE, &advice) == 0) hinted = length;
    }
    close(fd);
    return hinted;
}

/// Fills `facts` (MTFactCount values). Returns 0 when the bundle looks loadable,
/// a positive reason otherwise (1 bad arguments, 2 bundle, 3 Info.plist,
/// 4 executable, 5 Mach-O, 6 no entry point, 7 no signature).
int MirsaMultitaskPrewarmBundle(const char *bundlePathC, int flags, int64_t *facts, int factCount) {
    if (!bundlePathC || !facts || factCount < MTFactCount) return 1;
    memset(facts, 0, sizeof(int64_t) * (size_t)factCount);
    @autoreleasepool {
        NSString *bundle = [NSString stringWithUTF8String:bundlePathC];
        if (!bundle.length || ![bundle hasPrefix:@"/"] || ![bundle.pathExtension isEqualToString:@"app"] ||
            !MTDirectory(bundle)) { facts[MTFactStatus] = 2; return 2; }

        NSString *infoPath = [bundle stringByAppendingPathComponent:@"Info.plist"];
        struct stat infoStat;
        if (!MTRegularFile(infoPath, &infoStat)) { facts[MTFactStatus] = 3; return 3; }
        facts[MTFactInfoSize] = infoStat.st_size;
        facts[MTFactInfoMTime] = MTNanoseconds(infoStat.st_mtimespec);
        NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:infoPath];
        NSString *exeName = [info[@"CFBundleExecutable"] isKindOfClass:NSString.class] ? info[@"CFBundleExecutable"] : nil;
        if (!exeName.length || [exeName containsString:@"/"] || [exeName hasPrefix:@"."]) { facts[MTFactStatus] = 3; return 3; }

        NSString *exe = [bundle stringByAppendingPathComponent:exeName];
        int fd = open(exe.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
        if (fd < 0) { facts[MTFactStatus] = 4; return 4; }
        struct stat st;
        if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size <= (off_t)sizeof(struct mach_header_64)) {
            close(fd); facts[MTFactStatus] = 4; return 4;
        }
        facts[MTFactExeSize] = st.st_size;
        facts[MTFactExeMTime] = MTNanoseconds(st.st_mtimespec);
        facts[MTFactExeInode] = (int64_t)st.st_ino;
        facts[MTFactExeDevice] = (int64_t)st.st_dev;

        struct mach_header_64 header;
        if (pread(fd, &header, sizeof(header), 0) != (ssize_t)sizeof(header) || header.magic != MH_MAGIC_64 ||
            header.sizeofcmds == 0 || header.sizeofcmds > 4 * 1024 * 1024 ||
            (off_t)(sizeof(header) + header.sizeofcmds) > st.st_size) {
            close(fd); facts[MTFactStatus] = 5; return 5;
        }
        NSMutableData *commands = [NSMutableData dataWithLength:header.sizeofcmds];
        if (pread(fd, commands.mutableBytes, header.sizeofcmds, sizeof(header)) != (ssize_t)header.sizeofcmds) {
            close(fd); facts[MTFactStatus] = 5; return 5;
        }
        const uint8_t *cursor = commands.bytes;
        const uint8_t *end = cursor + commands.length;
        uint32_t sigOffset = 0, sigSize = 0;
        for (uint32_t i = 0; i < header.ncmds; i++) {
            if (cursor + sizeof(struct load_command) > end) break;
            const struct load_command *lc = (const struct load_command *)cursor;
            if (lc->cmdsize < sizeof(struct load_command) || cursor + lc->cmdsize > end) break;
            if (lc->cmd == LC_MAIN && lc->cmdsize >= sizeof(struct entry_point_command)) {
                facts[MTFactEntryOffset] = (int64_t)((const struct entry_point_command *)lc)->entryoff;
            } else if (lc->cmd == LC_CODE_SIGNATURE && lc->cmdsize >= sizeof(struct linkedit_data_command)) {
                const struct linkedit_data_command *cs = (const struct linkedit_data_command *)lc;
                sigOffset = cs->dataoff; sigSize = cs->datasize;
            }
            cursor += lc->cmdsize;
        }
        facts[MTFactHasSignature] = (sigSize > 0 && (off_t)sigOffset + sigSize <= st.st_size) ? 1 : 0;

        if ((flags & MTPrewarmAttachSignature) && facts[MTFactHasSignature]) {
            fsignatures_t sig = {0};
            sig.fs_file_start = 0;
            sig.fs_blob_start = (void *)(uintptr_t)sigOffset;
            sig.fs_blob_size = sigSize;
            facts[MTFactSignatureAttached] = fcntl(fd, F_ADDFILESIGS_RETURN, &sig) == 0 ? 1 : 0;
        }
        close(fd);

        if (flags & MTPrewarmReadAhead) {
            long long budget = MTMaxBytes;
            long long warmed = MTReadAhead(exe, budget);
            int files = warmed > 0 ? 1 : 0;
            budget -= warmed;
            NSString *frameworks = [bundle stringByAppendingPathComponent:@"Frameworks"];
            if (MTDirectory(frameworks)) {
                NSArray<NSString *> *names = [[NSFileManager.defaultManager contentsOfDirectoryAtPath:frameworks error:nil]
                                              sortedArrayUsingSelector:@selector(compare:)];
                for (NSString *name in names) {
                    if (files >= MTMaxFiles || budget <= 0) break;
                    if ([name hasPrefix:@"."] || [name containsString:@"/"]) continue;
                    NSString *candidate = nil;
                    if ([name.pathExtension isEqualToString:@"dylib"]) {
                        candidate = [frameworks stringByAppendingPathComponent:name];
                    } else if ([name.pathExtension isEqualToString:@"framework"]) {
                        NSString *dir = [frameworks stringByAppendingPathComponent:name];
                        if (!MTDirectory(dir)) continue;
                        candidate = [dir stringByAppendingPathComponent:name.stringByDeletingPathExtension];
                    }
                    if (!candidate || !MTRegularFile(candidate, NULL)) continue;
                    long long hinted = MTReadAhead(candidate, budget);
                    if (hinted > 0) { files++; budget -= hinted; warmed += hinted; }
                }
            }
            facts[MTFactWarmedFiles] = files;
            facts[MTFactWarmedBytes] = warmed;
        }

        if (facts[MTFactEntryOffset] <= 0) { facts[MTFactStatus] = 6; return 6; }
        if (!facts[MTFactHasSignature]) { facts[MTFactStatus] = 7; return 7; }
        facts[MTFactStatus] = 0;
        return 0;
    }
}
