#include <stdint.h>
#if defined(__APPLE__)
#include <TargetConditionals.h>
#endif
#if defined(__APPLE__) && TARGET_OS_IPHONE && !TARGET_OS_SIMULATOR && defined(__aarch64__)
#include <unistd.h>
#include <sys/mman.h>
#include <string.h>
#include <libkern/OSCacheControl.h>
#if __has_feature(ptrauth_calls)
#include <ptrauth.h>
#endif
extern int csops(pid_t, unsigned int, void *, size_t);
static uint32_t mirsa_jit68_flags(void) {
    uint32_t flags = 0;
    return csops(getpid(), 0, &flags, sizeof(flags)) == 0 ? flags : 0;
}
int MirsaJIT68HostEntitled(void) { return (mirsa_jit68_flags() & 0x4u) != 0; }
int MirsaJIT68Probe(uint32_t os_major) {
    /* This is ordinary debugger-authorized memory, not a TXM workaround. */
    if (os_major >= 26 || os_major < 18) return -1;
    if ((mirsa_jit68_flags() & (0x4u | 0x10000000u)) != (0x4u | 0x10000000u)) return -2;
    long page = sysconf(_SC_PAGESIZE);
    if (page <= 0) return -3;
    void *memory = mmap(NULL, (size_t)page, PROT_READ | PROT_WRITE,
                        MAP_PRIVATE | MAP_ANON, -1, 0);
    if (memory == MAP_FAILED) return -3;
    /* mov w0, #42; ret. The result must come from the generated executable page. */
    const uint32_t code[] = { 0x52800540u, 0xd65f03c0u };
    memcpy(memory, code, sizeof(code));
    sys_icache_invalidate(memory, sizeof(code));
    if (mprotect(memory, (size_t)page, PROT_READ | PROT_EXEC) != 0) {
        munmap(memory, (size_t)page); return -4;
    }
    void *entry = memory;
#if __has_feature(ptrauth_calls)
    entry = ptrauth_sign_unauthenticated(entry, ptrauth_key_function_pointer, 0);
#endif
    int value = ((int (*)(void))entry)();
    munmap(memory, (size_t)page);
    return value == 42 ? 1 : -5;
}
#else
int MirsaJIT68HostEntitled(void) { return 0; }
int MirsaJIT68Probe(uint32_t os_major) { (void)os_major; return -1; }
#endif
