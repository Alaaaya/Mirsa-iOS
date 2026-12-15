#ifndef MIRSA_NOTES_READ_PROBE_CORE_H
#define MIRSA_NOTES_READ_PROBE_CORE_H
#include <sys/stat.h>
#include <sys/types.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <stddef.h>
#include <string.h>
#define MIRSA_NOTES_REPORT_CAP 32768u
typedef struct { int fd; size_t used; int failed; } MirsaNotesWriter;
/* The caller establishes exclusive/no-follow creation. Revalidate the resulting
   descriptor, not its pathname. Never reopen or truncate a supplied destination. */
static inline int MirsaNotesPrivateReportFD(int fd) {
    struct stat s;
    int f = fcntl(fd, F_GETFL);
    return f >= 0 && (f & O_ACCMODE) == O_WRONLY && !(f & O_APPEND) &&
        fstat(fd, &s) == 0 && S_ISREG(s.st_mode) && s.st_uid == geteuid() &&
        (s.st_mode & 0777) == 0600 && s.st_nlink == 1 && s.st_size == 0;
}
static inline int MirsaNotesWrite(MirsaNotesWriter *w, const char *p, size_t n) {
    if (w->failed || w->used > MIRSA_NOTES_REPORT_CAP || n > MIRSA_NOTES_REPORT_CAP - w->used) { w->failed = 1; return 0; }
    while (n) {
        ssize_t k = pwrite(w->fd, p, n, (off_t)w->used);
        if (k < 0 && errno == EINTR) continue;
        if (k <= 0) { w->failed = 1; return 0; }
        w->used += (size_t)k; p += k; n -= (size_t)k;
    }
    return 1;
}
/* Runtime metadata only. Escape newlines and arbitrary non-ASCII bytes so a
   metadata name cannot forge report records. Bound every individual string. */
static inline void MirsaNotesField(MirsaNotesWriter *w, const char *s) {
    static const char h[] = "0123456789abcdef";
    if (!s) { MirsaNotesWrite(w, "<unavailable>", 13); return; }
    size_t i;
    for (i = 0; i < 512 && s[i]; i++) {
        unsigned char c = (unsigned char)s[i];
        if (c >= 32 && c <= 126 && c != '\\') MirsaNotesWrite(w, (const char *)&s[i], 1);
        else { char out[4] = {'\\', 'x', h[c >> 4], h[c & 15]}; MirsaNotesWrite(w, out, 4); }
        if (w->failed) return;
    }
    if (i == 512) MirsaNotesWrite(w, "<capped>", 8);
}
#endif
