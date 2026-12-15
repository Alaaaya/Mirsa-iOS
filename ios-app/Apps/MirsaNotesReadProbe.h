#ifndef MIRSA_NOTES_READ_PROBE_H
#define MIRSA_NOTES_READ_PROBE_H
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif
/* Host-only, one process attempt. Persistently consume opt-in BEFORE dlopen.
   Open a NEW private host report O_CREAT|O_EXCL|O_NOFOLLOW|O_WRONLY, mode 0600,
   before switching HOME. Caller owns fd; helper duplicates it. No guest defaults.
   Pass actual getenv("HOME") after HOME switch and expected guest data root.
   Call Begin before dlopen, Discover once after successful dlopen before entry.
   If dlopen fails call Discover anyway to release the duplicate. No retries.
   Discovery ONLY: no verified URL boundary, hooks, payloads or instance access.
   No actual Notes read-path attribution is claimed by this fallback. */
bool MirsaNotesReadProbeBegin(bool consumedHostOptIn, int exclusiveEmptyHostFD,
                             const char *activeHOME, const char *expectedGuestData);
void MirsaNotesReadProbeDiscoverLoadedClass(void);
#ifdef __cplusplus
}
#endif
#endif
