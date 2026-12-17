// Included once by main.m. No Foundation or environment-dependent root lookup.
#ifndef MIRSA_HOST_ROOTS_H
#define MIRSA_HOST_ROOTS_H
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <limits.h>
#include <string.h>
#include <stdlib.h>
#include <stdio.h>
#include <errno.h>
#include <ctype.h>
#ifdef __APPLE__
#include <TargetConditionals.h>
#endif
#ifndef TARGET_OS_SIMULATOR
#define TARGET_OS_SIMULATOR 0
#endif
// Entry-point path shape is platform-specific. The inode/environment capture below
// remains mandatory; this predicate never authorizes traversal or guest roots.
static inline int mh_uuid_component(const char *value, size_t length) {
    if (length != 36) return 0;
    for (size_t i = 0; i < length; i++) {
        if (i == 8 || i == 13 || i == 18 || i == 23) {
            if (value[i] != '-') return 0;
        } else if (!isxdigit((unsigned char)value[i])) return 0;
    }
    return 1;
}
int MirsaHostContainerPathAllowed(const char *home) {
    if (!home || home[0] != '/' || strstr(home, "//")) return 0;
    for (const char *p = home; *p; p++) {
        if (*p == '/' && p[1] == '.' &&
            (!p[2] || p[2] == '/' || (p[2] == '.' && (!p[3] || p[3] == '/')))) return 0;
    }
#if TARGET_OS_SIMULATOR
    const char *marker = "/CoreSimulator/Devices/";
    const char *device = strstr(home, marker);
    if (!device || device == home) return 0;
    device += strlen(marker);
    const char *tail = strchr(device, '/');
    if (!tail || !mh_uuid_component(device, (size_t)(tail - device))) return 0;
    const char *suffix = "/data/Containers/Data/Application/";
    if (strncmp(tail, suffix, strlen(suffix))) return 0;
    const char *app = tail + strlen(suffix);
#else
    const char *prefix = "/private/var/mobile/Containers/Data/Application/";
    if (strncmp(home, prefix, strlen(prefix))) return 0;
    const char *app = home + strlen(prefix);
#endif
    return mh_uuid_component(app, strlen(app));
}
static int mh_attempted, mh_homefd = -1;
static char mh_home[PATH_MAX], mh_tmp[PATH_MAX], mh_cache[PATH_MAX];
static char mh_last_error[128] = "host_capture_not_run";
static struct stat mh_identity, mh_roots_identity[2];
static int mh_roots_fd[2] = {-1, -1};
const char *MirsaHostRootsLastError(void) { return mh_last_error; }
static int mh_same(struct stat a, struct stat b) {
    return a.st_dev == b.st_dev && a.st_ino == b.st_ino &&
        (a.st_mode & S_IFMT) == (b.st_mode & S_IFMT);
}
static int mh_resolve_dir(const char *path, char *out, size_t out_sz) {
    if (!path || out_sz < PATH_MAX) return 0;
    if (realpath(path, out)) return 1;
#ifdef F_GETPATH
    int saved_err = errno;
    int fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd >= 0) {
        int rc = fcntl(fd, F_GETPATH, out);
        int getpath_err = errno;
        close(fd);
        if (rc == 0) return 1;
        errno = getpath_err;
    } else {
        errno = saved_err;
    }
#endif
    return 0;
}
// Called only at entry, before the guest loader can mutate process globals.
void MirsaHostRootsCapture(const char *home, const char *initialHome) {
    if (mh_attempted++) return;
    char real[PATH_MAX], initial[PATH_MAX]; struct stat named, opened;
    if (!home || !initialHome) {
        snprintf(mh_last_error, sizeof(mh_last_error), "host_capture_rejected_args");
        return;
    }
    if (!mh_resolve_dir(home, real, sizeof(real))) {
        snprintf(mh_last_error, sizeof(mh_last_error), "host_resolve_home_errno=%d", errno);
        return;
    }
    if (!mh_resolve_dir(initialHome, initial, sizeof(initial))) {
        snprintf(mh_last_error, sizeof(mh_last_error), "host_resolve_initial_errno=%d", errno);
        return;
    }
    if (strcmp(real, initial)) {
        snprintf(mh_last_error, sizeof(mh_last_error), "host_home_env_mismatch");
        return;
    }
    if (strstr(real, "/AirCardApps/") || strstr(real, "/Container/Data") || !strcmp(real, "/")) {
        snprintf(mh_last_error, sizeof(mh_last_error), "host_path_inside_guest");
        return;
    }
    if (lstat(real, &named) || !S_ISDIR(named.st_mode)) {
        snprintf(mh_last_error, sizeof(mh_last_error), "host_lstat_errno=%d", errno);
        return;
    }
    // Require only the OS container itself, never sandbox-inaccessible /var/mobile ancestors.
    int fd = open(real, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) {
        snprintf(mh_last_error, sizeof(mh_last_error), "host_open_errno=%d", errno);
        return;
    }
    if (fstat(fd, &opened) || !mh_same(named, opened)) {
        snprintf(mh_last_error, sizeof(mh_last_error), "host_stat_mismatch");
        close(fd);
        return;
    }
    mh_homefd = fd; mh_identity = opened;
    strcpy(mh_home, real);
    if (snprintf(mh_tmp, sizeof(mh_tmp), "%s/tmp", real) >= (int)sizeof(mh_tmp) ||
        snprintf(mh_cache, sizeof(mh_cache), "%s/Library/Caches", real) >= (int)sizeof(mh_cache)) {
        snprintf(mh_last_error, sizeof(mh_last_error), "host_path_too_long");
        close(fd); mh_homefd = -1; return;
    }
    snprintf(mh_last_error, sizeof(mh_last_error), "ok");
    int library = openat(fd, "Library", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    mh_roots_fd[0] = openat(fd, "tmp", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (library >= 0) {
        mh_roots_fd[1] = openat(library, "Caches", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        close(library);
    }
    for (int i = 0; i < 2; i++) {
        if (mh_roots_fd[i] >= 0 && fstat(mh_roots_fd[i], &mh_roots_identity[i])) {
            close(mh_roots_fd[i]); mh_roots_fd[i] = -1;
        }
    }
}
// Check every container-relative ancestor without following any link. Existing path only.
int MirsaHostPathValid(const char *path) {
    struct stat named, opened;
    if (mh_homefd < 0 || !path || lstat(mh_home, &named) || fstat(mh_homefd, &opened) ||
        !mh_same(named, mh_identity) || !mh_same(opened, mh_identity)) return 0;
    size_t n = strlen(mh_home);
    if (strncmp(path, mh_home, n) || path[n] != '/') return 0;
    const char *rel = path + n + 1;
    if (!(strncmp(rel, "tmp", 3) == 0 && (!rel[3] || rel[3] == '/')) &&
        !(strncmp(rel, "Library/Caches", 14) == 0 && (!rel[14] || rel[14] == '/'))) return 0;
    int kind = !strncmp(rel, "tmp", 3) ? 0 : 1;
    struct stat rootNamed, rootOpened;
    const char *rootPath = kind == 0 ? mh_tmp : mh_cache;
    if (mh_roots_fd[kind] < 0 || lstat(rootPath, &rootNamed) ||
        fstat(mh_roots_fd[kind], &rootOpened) ||
        !mh_same(rootNamed, mh_roots_identity[kind]) || !mh_same(rootOpened, mh_roots_identity[kind])) return 0;
    if (strstr(rel, "AirCardApps") || strstr(rel, "Container/Data")) return 0;
    char copy[PATH_MAX]; if (strlen(rel) >= sizeof(copy)) return 0;
    strcpy(copy, rel); int fd = dup(mh_homefd); if (fd < 0) return 0;
    char *save = NULL, *part = strtok_r(copy, "/", &save);
    while (part) {
        if (!strcmp(part, ".") || !strcmp(part, "..")) { close(fd); return 0; }
        struct stat s;
        if (fstatat(fd, part, &s, AT_SYMLINK_NOFOLLOW) || !S_ISDIR(s.st_mode)) { close(fd); return 0; }
        int next = openat(fd, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (next < 0) { close(fd); return 0; }
        if (fstat(next, &opened) || !mh_same(s, opened)) { close(next); close(fd); return 0; }
        close(fd); fd = next; part = strtok_r(NULL, "/", &save);
    }
    close(fd); return 1;
}
// Returned descriptor is owned by caller. Anchor remains process-private and immutable.
int MirsaHostHomeDupFD(void) {
    struct stat named, opened;
    if (mh_homefd < 0 || lstat(mh_home, &named) || fstat(mh_homefd, &opened) ||
        !mh_same(named, mh_identity) || !mh_same(opened, mh_identity)) return -1;
    return fcntl(mh_homefd, F_DUPFD_CLOEXEC, 0);
}
const char *MirsaHostHomePath(void) {
    int fd = MirsaHostHomeDupFD();
    if (fd < 0) return NULL;
    close(fd); return mh_home;
}
// Lexical mapping is limited to the captured home's OS /var spelling, never descendants.
static const char *mh_relative_home(const char *path, const char *home, char *aliasHome, size_t capacity) {
    if (!path || !home || path[0] != '/') return NULL;
    const char *component = path;
    while (*component) {
        while (*component == '/') component++;
        const char *end = component; while (*end && *end != '/') end++;
        size_t n = (size_t)(end - component);
        if ((n == 1 && component[0] == '.') || (n == 2 && component[0] == '.' && component[1] == '.')) return NULL;
        component = end;
    }
    size_t n = strlen(home);
    if (!strncmp(path, home, n) && (!path[n] || path[n] == '/')) return path + n;
    const char *alias = NULL;
    if (!strncmp(home, "/private/var/", 13) || !strcmp(home, "/private/var")) alias = home + 8;
    else if (!strncmp(home, "/var/", 5) || !strcmp(home, "/var")) {
        if (snprintf(aliasHome, capacity, "/private%s", home) >= (int)capacity) return NULL;
        alias = aliasHome;
    }
    if (!alias) return NULL;
    if (alias != aliasHome) {
        if (strlen(alias) >= capacity) return NULL;
        strcpy(aliasHome, alias);
    }
    n = strlen(aliasHome);
    return !strncmp(path, aliasHome, n) && (!path[n] || path[n] == '/') ? path + n : NULL;
}
// Shared trusted-directory API. Caller owns returned FD. Works for persistent guest
// data and Documents/Backups; disposable-root restrictions remain in MirsaHostPathValid.
int MirsaHostOpenDirectory(const char *path) {
    char aliasHome[PATH_MAX] = {0};
    const char *relative = mh_relative_home(path, mh_home, aliasHome, sizeof(aliasHome));
    if (!relative) return -1;
    int fd = MirsaHostHomeDupFD();
    if (fd < 0) return -1;
    // An alias is trusted only when that exact home spelling names our pinned OS inode.
    if (aliasHome[0]) {
        struct stat alias;
        if (lstat(aliasHome, &alias) || !mh_same(alias, mh_identity)) { close(fd); return -1; }
    }
    char copy[PATH_MAX];
    if (strlen(relative) >= sizeof(copy)) { close(fd); return -1; }
    strcpy(copy, relative);
    char *save = NULL;
    for (char *part = strtok_r(copy, "/", &save); part; part = strtok_r(NULL, "/", &save)) {
        struct stat named, opened;
        if (fstatat(fd, part, &named, AT_SYMLINK_NOFOLLOW) || !S_ISDIR(named.st_mode)) { close(fd); return -1; }
        int next = openat(fd, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (next < 0) { close(fd); return -1; }
        if (fstat(next, &opened) || !mh_same(named, opened) || opened.st_uid != getuid()) {
            close(next); close(fd); return -1;
        }
        close(fd); fd = next;
    }
    int check = MirsaHostHomeDupFD();
    if (check < 0) { close(fd); return -1; }
    close(check);
    return fd;
}
const char *MirsaHostRoot(int kind) {
    const char *path = kind == 0 ? mh_tmp : kind == 1 ? mh_cache : NULL;
    return path && MirsaHostPathValid(path) ? path : NULL;
}
#endif
