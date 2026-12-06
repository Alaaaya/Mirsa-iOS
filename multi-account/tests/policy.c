#include "../MirsaContainerPolicy.h"
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
int main(void) {
    MCContext a, b;
    const char *id = "12345678-1234-1234-1234-123456789abc";
    const char *other = "12345678-1234-1234-1234-123456789abd";
    assert(mc_context_init(&a, "/sandbox/app", id));
    assert(mc_context_init(&b, "/sandbox/app", other));
    assert(!mc_identifier_valid("../../escape"));
    assert(!mc_identifier_valid("12345678-1234-1234-1234-123456789abC"));
    assert(!mc_context_init(&b, "/sandbox/app/..", other));
    char x[4096], y[4096];
    assert(mc_path(&b, "/sandbox/app/Documents/a", x, sizeof x) == MC_INVALID);
    assert(mc_context_init(&b, "/sandbox/app", other));
    const char *folders[] = {"Documents", "Library", "tmp"};
    for (size_t i = 0; i < 3; ++i) {
        char input[100];
        snprintf(input, sizeof input, "/sandbox/app/%s/file.db", folders[i]);
        assert(mc_path(&a, input, x, sizeof x) == MC_REDIRECT);
        assert(mc_path(&b, input, y, sizeof y) == MC_REDIRECT);
        assert(strcmp(x, y));
        assert(strstr(x, id));
        assert(mc_path(&a, x, y, sizeof y) == MC_DENY);
    }
    const char *bad[] = {"/sandbox/app/Documents/../Library/x", "/sandbox/app//Documents/x",
        "/sandbox/app/Documents/./x", "/sandbox/app/Documents/x/", "Documents/x",
        "/sandbox/app/Documents/hi\\there", "/sandbox/app/Documents/a\nb"};
    for (size_t i = 0; i < sizeof bad / sizeof *bad; ++i)
        assert(mc_path(&a, bad[i], x, sizeof x) == MC_INVALID);
    const char *deny[] = {"/sandbox/app2/Documents/x", "/sandbox/app/.mirsa-containers/x",
        "/sandbox/app/DocumentsOther/x", "/sandbox/app", "/group/shared/x", "/private/sandbox/app/Documents/x"};
    for (size_t i = 0; i < sizeof deny / sizeof *deny; ++i)
        assert(mc_path(&a, deny[i], x, sizeof x) == MC_DENY);
    assert(mc_path(&a, "/sandbox/app/Documents/x", x, 3) == MC_INVALID && !*x);
    assert(mc_key(&a, (const unsigned char *)"account:one", 11, x, sizeof x));
    assert(mc_key(&b, (const unsigned char *)"account:one", 11, y, sizeof y));
    assert(strcmp(x, y));
    assert(!mc_key(&a, (const unsigned char *)"a\0b", 3, x, sizeof x));
    assert(!mc_key(&a, (const unsigned char *)"x", SIZE_MAX, x, sizeof x));
    assert(!mc_key(&a, (const unsigned char *)"x", 1, x, 2));
    assert(mc_key(&a, (const unsigned char *)"", 0, x, sizeof x));
    puts("container policy assertions passed");
}
