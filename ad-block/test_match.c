#include "MirsaAdMatch.h"
#include <stdio.h>
#include <string.h>
static int fails;
#define T(h, want) do { int g = MirsaAdHostBlocked(h); if (g != (want)) { printf("FAIL %s got %d\n", h, g); fails++; } } while (0)
int main(void) {
    size_t n = MirsaAdLoadList("# c\ndoubleclick.net\n=adservice.google.com\n  AdNXS.com  \n=bad\n:x\n");
    if (n != 3) { printf("FAIL count %zu\n", n); fails++; }
    T("doubleclick.net", 1); T("DoubleClick.NET.", 1); T("googleads.g.doubleclick.net", 1);
    T("x.doubleclick.net:443", 1); T("adnxs.com", 1); T("ib.adnxs.com", 1);
    T("notdoubleclick.net", 0); T("doubleclick.net.evil.com", 0); T("doubleclick.network", 0);
    T("adservice.google.com", 1); T("x.adservice.google.com", 0); T("google.com", 0); T("accounts.google.com", 0);
    T("", 0); if (MirsaAdHostBlocked(NULL)) fails++; T("127.0.0.1", 0); T("[::1]", 0); T("a..doubleclick.net", 0); T("a b.doubleclick.net", 0);
    T("api.example.com", 0);
    if (fails == 0) puts("OK");
    return fails != 0;
}
