#ifdef MIRSA_BACKUP_HOST_ALIAS_FIXTURE
#include "../ios-app/Apps/MirsaHostRoots.h"
#include <assert.h>
int main(void) {
    struct Case { const char *home, *path, *relative; } cases[] = {
        {"/private/var/mobile/HOST", "/var/mobile/HOST/Documents/Backups", "/Documents/Backups"},
        {"/private/var/mobile/HOST", "/private/var/mobile/HOST/Library/Application Support/AirCardApps/Container/Data/G/Library", "/Library/Application Support/AirCardApps/Container/Data/G/Library"},
        {"/var/mobile/HOST", "/private/var/mobile/HOST/Documents/Backups", "/Documents/Backups"},
        {"/private/var/mobile/HOST", "/var/mobile/HOST-sibling/Documents", NULL},
        {"/private/var/mobile/HOST", "/some/var/mobile/HOST/Documents", NULL},
        {"/private/var/mobile/HOST", "/var/mobile/HOST/../other", NULL},
        {"/private/var/mobile/HOST", "/var/mobile/HOST/link/../Documents", NULL},
        {"/private/var/mobile/HOST", "/var/mobile/HOST/./Documents", NULL},
        {"/private/var/mobile/HOST", "/tmp/HOST/Documents", NULL},
        {"/tmp/HOST", "/private/tmp/HOST/Documents", NULL}
    };
    for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
        char alias[PATH_MAX] = {0};
        const char *r = mh_relative_home(cases[i].path, cases[i].home, alias, sizeof(alias));
        assert(cases[i].relative ? r && !strcmp(r, cases[i].relative) : !r);
    }
    // Pure lexical matching is not authorization; absent captured inode always fails closed.
    assert(MirsaHostOpenDirectory("/var/mobile/HOST/Documents/Backups") == -1);
    puts("PASS backup host alias lexical boundaries and absent-capture denial");
}
#endif
