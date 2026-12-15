#include "../ios-app/Apps/MirsaLaunchGeneration.h"
#include <assert.h>
#include <stdio.h>
int main(void) {
    MirsaLaunchGeneration s = {0};
    uint64_t a = MirsaLaunchBegin(&s);
    assert(MirsaLaunchCurrent(&s, a)); /* signing reservation captured */
    assert(MirsaLaunchInvalidate(&s, a, false)); /* navigate during signing */
    assert(!MirsaLaunchCurrent(&s, a)); /* late sign result cannot launch */
    uint64_t b = MirsaLaunchBegin(&s);
    assert(b != a && !MirsaLaunchCurrent(&s, a));
    assert(!MirsaLaunchCommit(&s, a)); /* old callback cannot commit B */
    assert(!MirsaLaunchInvalidate(&s, a, false)); /* old cleanup cannot clear B */
    assert(MirsaLaunchCurrent(&s, b));
    assert(MirsaLaunchInvalidate(&s, b, true)); /* precommit background cancels */
    b = MirsaLaunchBegin(&s);
    assert(MirsaLaunchCommit(&s, b));
    assert(!MirsaLaunchInvalidate(&s, b, true)); /* intended restart background */
    assert(MirsaLaunchCurrent(&s, b));
    assert(MirsaLaunchInvalidate(&s, b, false)); /* explicit navigation always cancels */
    assert(!MirsaLaunchCurrent(&s, b)); /* delayed fallback/auth/add/LS/kill no-op */
    for (int i = 0; i < 10000; i++) {
        a = MirsaLaunchBegin(&s);
        assert(MirsaLaunchCommit(&s, a));
        b = MirsaLaunchBegin(&s);
        assert(!MirsaLaunchCurrent(&s, a));
        assert(!MirsaLaunchInvalidate(&s, a, false));
        assert(MirsaLaunchCurrent(&s, b));
        assert(MirsaLaunchInvalidate(&s, b, false)); /* denied permission/error */
        assert(!MirsaLaunchCurrent(&s, b)); /* no terminal callback authorized */
    }
    puts("PASS production generation helper: late signing, navigation, background phases, cancel/new request, denial invalidation, 10000 stale callback cycles");
}
