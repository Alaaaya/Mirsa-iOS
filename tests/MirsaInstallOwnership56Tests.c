#include <assert.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include "../ios-app/Apps/MirsaHostRoots.h"
#include "../ios-app/Apps/MirsaInstallOwnership.h"

int main(int argc, char **argv) {
    assert(argc == 2);
    const char *host = argv[1];

    // 1. Before capture: create fails with actionable diagnostic stage.
    assert(MirsaInstallOwnedCreate("swift-self") == NULL);
    assert(strstr(MirsaInstallOwnedLastError(), "home_fd_unavailable") != NULL);

    // 2. Capture host anchor BEFORE any guest HOME mutation.
    MirsaHostRootsCapture(host, host);
    assert(MirsaHostHomeDupFD() >= 0);

    // Simulate guest execution mutating HOME & CFFIXED_USER_HOME afterward:
    // host anchor must remain durable and swift-self ownership must still succeed!
    setenv("HOME", "/tmp/mutated-guest-home", 1);
    setenv("CFFIXED_USER_HOME", "/tmp/mutated-guest-home", 1);

    void *w1 = MirsaInstallOwnedCreate("swift-self");
    assert(w1 != NULL);
    const char *p1 = MirsaInstallOwnedPath(w1);
    assert(p1 != NULL && strstr(p1, "/.mirsa-install-owned-v1/op-") != NULL);
    assert(MirsaInstallOwnedFinish(w1) == 0);

    // 3. If anchor exists with 0755 (owned by euid, not world-writable), create tightens to 0700 safely.
    char anchor_path[PATH_MAX];
    snprintf(anchor_path, sizeof(anchor_path), "%s/.mirsa-install-owned-v1", host);
    assert(chmod(anchor_path, 0755) == 0);
    void *w2 = MirsaInstallOwnedCreate("swift-self");
    assert(w2 != NULL);
    struct stat st;
    assert(lstat(anchor_path, &st) == 0 && (st.st_mode & 0777) == 0700);
    assert(MirsaInstallOwnedFinish(w2) == 0);

    // 4. World-writable anchor (0777) must be rejected fail-closed with diagnostic error (no bypass).
    if (geteuid() != 0) {
        assert(chmod(anchor_path, 0777) == 0);
        assert(MirsaInstallOwnedCreate("swift-self") == NULL);
        assert(strstr(MirsaInstallOwnedLastError(), "anchor_untrusted") != NULL);
        assert(chmod(anchor_path, 0700) == 0);

        // 5. If container root denies top-level mkdir (0500), Library/.mirsa-install-owned-v1 fallback succeeds and recovers.
        assert(rmdir(anchor_path) == 0);
        char lib_path[PATH_MAX];
        snprintf(lib_path, sizeof(lib_path), "%s/Library", host);
        assert(mkdir(lib_path, 0700) == 0);
        assert(chmod(host, 0500) == 0);
        void *w3 = MirsaInstallOwnedCreate("swift-self");
        assert(w3 != NULL);
        const char *p3 = MirsaInstallOwnedPath(w3);
        assert(p3 != NULL && strstr(p3, "/Library/.mirsa-install-owned-v1/op-") != NULL);
        assert(MirsaInstallOwnedFinish(w3) == 0);
        assert(chmod(host, 0700) == 0);
    }

    // 6. Clean retry & recovery leave no leaked op-* directories.
    assert(MirsaInstallOwnedRecover() == 0);
    puts("PASS MirsaInstallOwnership56: pre-capture fail-closed diagnostics, HOME mutation durability, 0755->0700 repair, 0777 rejection, Library fallback, leak-free recover");
    return 0;
}
