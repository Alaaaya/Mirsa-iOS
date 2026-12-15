// Contract fixture compiles the real shared anchor, not a Swift FD injection seam.
#include "../ios-app/Apps/MirsaHostRoots.h"
#include <stdarg.h>
#include <errno.h>
static int deny_ancestors, denied;
static char allowed[PATH_MAX];
int __real_open(const char *, int, ...);
int __wrap_open(const char *path, int flags, ...) {
    mode_t mode = 0;
    if (flags & O_CREAT) {
        va_list ap; va_start(ap, flags); mode = va_arg(ap, int); va_end(ap);
    }
    if (deny_ancestors && path && path[0] == '/' &&
        (!strcmp(path, "/") || (strlen(path) < strlen(allowed) &&
         !strncmp(path, allowed, strlen(path)) && allowed[strlen(path)] == '/'))) {
        denied++; errno = EACCES; return -1;
    }
    return __real_open(path, flags, mode);
}
void FixtureCapture(const char *path, int invalid) {
    strcpy(allowed, path);
    MirsaHostRootsCapture(invalid ? "/not-a-host-capture" : path, path);
    deny_ancestors = 1;
}
int FixtureAncestorAttempts(void) { return denied; }
