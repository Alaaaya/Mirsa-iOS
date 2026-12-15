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
static int mh_attempted, mh_homefd = -1;
static char mh_home[PATH_MAX], mh_tmp[PATH_MAX], mh_cache[PATH_MAX];
static struct stat mh_identity, mh_roots_identity[2];
static int mh_roots_fd[2] = {-1, -1};
static int mh_same(struct stat a, struct stat b) {
    return a.st_dev == b.st_dev && a.st_ino == b.st_ino &&
        (a.st_mode & S_IFMT) == (b.st_mode & S_IFMT);
}
// Called only at entry, before the guest loader can mutate process globals.
void MirsaHostRootsCapture(const char *home, const char *initialHome) {
    if (mh_attempted++) return;
    char real[PATH_MAX], initial[PATH_MAX]; struct stat named, opened;
    if (!home || !initialHome || !realpath(home, real) || !realpath(initialHome, initial) ||
        strcmp(real, initial) || strstr(real, "/AirCardApps/") || strstr(real, "/Container/Data") ||
        !strcmp(real, "/") || lstat(real, &named) || !S_ISDIR(named.st_mode)) return;
    // Require only the OS container itself, never sandbox-inaccessible /var/mobile ancestors.
    int fd = open(real, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return;
    if (fstat(fd, &opened) || !mh_same(named, opened)) { close(fd); return; }
    mh_homefd = fd; mh_identity = opened;
    strcpy(mh_home, real);
    if (snprintf(mh_tmp, sizeof(mh_tmp), "%s/tmp", real) >= (int)sizeof(mh_tmp) ||
        snprintf(mh_cache, sizeof(mh_cache), "%s/Library/Caches", real) >= (int)sizeof(mh_cache)) {
        close(fd); mh_homefd = -1; return;
    }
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
const char *MirsaHostRoot(int kind) {
    const char *path = kind == 0 ? mh_tmp : kind == 1 ? mh_cache : NULL;
    return path && MirsaHostPathValid(path) ? path : NULL;
}
#endif
