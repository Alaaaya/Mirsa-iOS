#import "MirsaNotesReadProbe.h"
#import "MirsaNotesReadProbeCore.h"
#import <objc/runtime.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

static pthread_mutex_t probeLock = PTHREAD_MUTEX_INITIALIZER;
static bool attempted;
static MirsaNotesWriter writer = {-1, 0, 0};
#define TEXT(s) MirsaNotesWrite(&writer, s, sizeof(s)-1)

static void RootIdentity(const char *label, const char *path) {
    char line[256]; struct stat s;
    if (!path || path[0] != '/' || strnlen(path, 4097) > 4096) {
        int n = snprintf(line, sizeof(line), "%s unavailable=invalid_input\n", label);
        MirsaNotesWrite(&writer, line, (size_t)n); return;
    }
    if (lstat(path, &s) != 0) {
        int e = errno;
        int n = snprintf(line, sizeof(line), "%s exists=unknown error=%d\n", label, e);
        MirsaNotesWrite(&writer, line, (size_t)n); return;
    }
    int n = snprintf(line, sizeof(line), "%s exists=yes type=%s dev=%llu inode=%llu size=%lld mtime=%lld\n",
        label, S_ISDIR(s.st_mode) ? "directory" : S_ISLNK(s.st_mode) ? "symlink" : S_ISREG(s.st_mode) ? "file" : "other",
        (unsigned long long)s.st_dev, (unsigned long long)s.st_ino,
        (long long)s.st_size, (long long)s.st_mtime);
    MirsaNotesWrite(&writer, line, (size_t)n);
}

bool MirsaNotesReadProbeBegin(bool enabled, int fd, const char *home, const char *data) {
    pthread_mutex_lock(&probeLock);
    if (!enabled || attempted) { pthread_mutex_unlock(&probeLock); return false; }
    attempted = true;
    if (!MirsaNotesPrivateReportFD(fd)) { pthread_mutex_unlock(&probeLock); return false; }
    int copy = fcntl(fd, F_DUPFD_CLOEXEC, 3);
    if (copy < 0) { pthread_mutex_unlock(&probeLock); return false; }
    if (!MirsaNotesPrivateReportFD(copy)) { close(copy); pthread_mutex_unlock(&probeLock); return false; }
    writer.fd = copy;
    TEXT("notes_probe_version=1 mode=discovery_only\n");
    RootIdentity("active_HOME=<HOST_OR_GUEST_HOME>", home);
    RootIdentity("expected_data=<GUEST_DATA>", data);
    TEXT("actual_read_URL=UNAVAILABLE reason=no_verified_URL_bearing_boundary\n");
    TEXT("hooks_installed=0 instance_values_read=0\n");
    bool ok = !writer.failed;
    if (!ok) { close(writer.fd); writer.fd = -1; }
    pthread_mutex_unlock(&probeLock); return ok;
}

/* Only inspect dyld-owned loaded headers. No arbitrary path opening, no UUID
   derivation from executable data. Bound both count and command region. */
static void ImageUUID(const char *image) {
    if (!image) { TEXT("image_UUID=UNAVAILABLE\n"); return; }
    uint32_t count = _dyld_image_count();
    if (count > 4096) { TEXT("image_UUID=UNAVAILABLE image_cap\n"); return; }
    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (!name || strcmp(image, name)) continue;
        const struct mach_header *h = _dyld_get_image_header(i);
        if (!h || h->magic != MH_MAGIC_64) break;
        const struct mach_header_64 *mh = (const void *)h;
        if (mh->ncmds > 4096 || mh->sizeofcmds > 1024 * 1024) break;
        const unsigned char *p = (const void *)(mh + 1);
        size_t left = mh->sizeofcmds;
        for (uint32_t j = 0; j < mh->ncmds; j++) {
            if (left < sizeof(struct load_command)) break;
            const struct load_command *lc = (const void *)p;
            if (lc->cmdsize < sizeof(*lc) || lc->cmdsize > left || lc->cmdsize % 8) break;
            if (lc->cmd == LC_UUID && lc->cmdsize == sizeof(struct uuid_command)) {
                const struct uuid_command *u = (const void *)p;
                char b[64]; int n = snprintf(b, sizeof(b), "image_UUID=");
                for (unsigned k = 0; k < 16; k++) n += snprintf(b+n, sizeof(b)-(size_t)n, "%02x", u->uuid[k]);
                b[n++] = '\n'; MirsaNotesWrite(&writer, b, (size_t)n); return;
            }
            left -= lc->cmdsize; p += lc->cmdsize;
        }
        break;
    }
    TEXT("image_UUID=UNAVAILABLE\n");
}

void MirsaNotesReadProbeDiscoverLoadedClass(void) {
    pthread_mutex_lock(&probeLock);
    if (writer.fd < 0) { pthread_mutex_unlock(&probeLock); return; }
    /* objc_lookUpClass does not invoke +initialize or request guest properties. */
    Class cls = objc_lookUpClass("IGObjectDiskStorage");
    if (!cls) TEXT("class=IGObjectDiskStorage state=not_loaded\n");
    else {
        TEXT("class=IGObjectDiskStorage state=loaded\n");
        ImageUUID(class_getImageName(cls));
        unsigned n = 0;
        Method *methods = class_copyMethodList(cls, &n);
        char counts[96];
        int countLen = snprintf(counts, sizeof(counts), "declared_instance_method_count=%u\n", n);
        MirsaNotesWrite(&writer, counts, (size_t)countLen);
        unsigned cap = n < 128 ? n : 128;
        for (unsigned i = 0; methods && i < cap && !writer.failed; i++) {
            TEXT("declared_instance_method name=");
            MirsaNotesField(&writer, sel_getName(method_getName(methods[i])));
            TEXT(" encoding="); MirsaNotesField(&writer, method_getTypeEncoding(methods[i])); TEXT("\n");
        }
        if (n > cap) TEXT("methods=capped\n");
        free(methods);
        Ivar *ivars = class_copyIvarList(cls, &n);
        countLen = snprintf(counts, sizeof(counts), "declared_ivar_count=%u\n", n);
        MirsaNotesWrite(&writer, counts, (size_t)countLen);
        cap = n < 128 ? n : 128;
        for (unsigned i = 0; ivars && i < cap && !writer.failed; i++) {
            TEXT("declared_ivar name="); MirsaNotesField(&writer, ivar_getName(ivars[i]));
            TEXT(" encoding="); MirsaNotesField(&writer, ivar_getTypeEncoding(ivars[i])); TEXT("\n");
        }
        if (n > cap) TEXT("ivars=capped\n");
        free(ivars);
    }
    TEXT("probe_complete=yes\n");
    close(writer.fd); writer.fd = -1;
    pthread_mutex_unlock(&probeLock);
}
