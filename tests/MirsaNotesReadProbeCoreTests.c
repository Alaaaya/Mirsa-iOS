#define _POSIX_C_SOURCE 200809L
#include "../ios-app/Apps/MirsaNotesReadProbeCore.h"
#include <assert.h>
#include <stdlib.h>
#include <stdio.h>
int main(void) {
    char name[] = "/tmp/mirsa-notes-probe-test-XXXXXX";
    int fd = mkstemp(name); assert(fd >= 0); assert(fchmod(fd, 0600) == 0);
    /* Production requires a write-only descriptor. */
    assert(!MirsaNotesPrivateReportFD(fd)); close(fd);
    fd = open(name, O_WRONLY | O_NOFOLLOW); assert(fd >= 0);
    assert(MirsaNotesPrivateReportFD(fd));
    assert(fchmod(fd, 0644) == 0); assert(!MirsaNotesPrivateReportFD(fd));
    assert(fchmod(fd, 0600) == 0);
    char linkname[256]; snprintf(linkname, sizeof(linkname), "%s-link", name);
    assert(link(name, linkname) == 0); assert(!MirsaNotesPrivateReportFD(fd));
    assert(unlink(linkname) == 0);
    int flags = fcntl(fd, F_GETFL); assert(fcntl(fd, F_SETFL, flags | O_APPEND) == 0);
    assert(!MirsaNotesPrivateReportFD(fd)); assert(fcntl(fd, F_SETFL, flags) == 0);
    MirsaNotesWriter w = {fd, 0, 0};
    MirsaNotesField(&w, "method\n\\\001");
    assert(!w.failed); assert(w.used == strlen("method\\x0a\\x5c\\x01"));
    assert(!MirsaNotesPrivateReportFD(fd)); close(fd);
    fd = open(name, O_RDONLY); char b[128] = {0};
    assert(read(fd, b, sizeof(b)) == (ssize_t)w.used);
    assert(strcmp(b, "method\\x0a\\x5c\\x01") == 0); close(fd);
    fd = open(name, O_WRONLY | O_TRUNC); assert(fd >= 0);
    w = (MirsaNotesWriter){fd, 0, 0};
    char longName[700]; memset(longName, 'a', sizeof(longName)); longName[699] = 0;
    MirsaNotesField(&w, longName); assert(w.used == 520); assert(!w.failed);
    w.used = MIRSA_NOTES_REPORT_CAP - 1;
    assert(!MirsaNotesWrite(&w, "xx", 2)); assert(w.failed);
    struct stat s; assert(fstat(fd, &s) == 0 && s.st_size == 520);
    assert(!MirsaNotesWrite(&w, "x", 1));
    close(fd); assert(!MirsaNotesPrivateReportFD(fd));
    assert(unlink(name) == 0);
    int pipes[2]; assert(pipe(pipes) == 0); assert(!MirsaNotesPrivateReportFD(pipes[1]));
    close(pipes[0]); close(pipes[1]);
    puts("MirsaNotesReadProbe production C tests passed");
    return 0;
}
