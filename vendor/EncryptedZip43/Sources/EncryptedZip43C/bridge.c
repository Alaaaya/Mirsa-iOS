#include "EncryptedZip43.h"
#include "mz.h"
#include "mz_strm.h"
#include "mz_zip.h"
#include "mz_zip_rw.h"
#include "mz_strm_os.h"
#include <stdlib.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>

typedef struct { void *handle; void *stream; mz_zip_file *info; const char *password; int first; } ez_reader;
void *ez43_reader_open(const char *path, const char *password) {
    ez_reader *r = calloc(1, sizeof(*r));
    if (!r) return NULL;
    r->handle = mz_zip_create();
    r->stream = mz_stream_os_create();
    r->password = password;
    r->first = 1;
    if (!r->handle || !r->stream) { ez43_reader_delete(r); return NULL; }
    mz_zip_set_recover(r->handle, 0);
    /* Direct single-file stream: never follow split-volume paths or decompress
       a compressed central directory before the caller's resource checks. */
    if (mz_stream_open(r->stream, path, MZ_OPEN_MODE_READ) != MZ_OK ||
        mz_zip_open(r->handle, r->stream, MZ_OPEN_MODE_READ) != MZ_OK) {
        ez43_reader_delete(r); return NULL;
    }
    uint32_t disk = 0;
    if (mz_zip_get_disk_number_with_cd(r->handle, &disk) != MZ_OK || disk != 0) {
        ez43_reader_delete(r); return NULL;
    }
    return r;
}
int32_t ez43_reader_next(void *opaque) {
    ez_reader *r = opaque;
    int32_t rc = r->first ? mz_zip_goto_first_entry(r->handle) : mz_zip_goto_next_entry(r->handle);
    r->first = 0; r->info = NULL;
    if (rc == MZ_END_OF_LIST) return 0;
    if (rc != MZ_OK) return rc;
    rc = mz_zip_entry_get_info(r->handle, &r->info);
    if (rc == MZ_OK && (r->info->disk_number != 0 ||
        (r->info->linkname && *r->info->linkname) ||
        mz_zip_entry_is_symlink(r->handle) == MZ_OK)) return MZ_DATA_ERROR;
    return rc == MZ_OK ? 1 : rc;
}
const char *ez43_reader_name(void *r) { return ((ez_reader *)r)->info->filename; }
int32_t ez43_reader_name_length(void *r) { return ((ez_reader *)r)->info->filename_size; }
int64_t ez43_reader_size(void *r) { return ((ez_reader *)r)->info->uncompressed_size; }
uint32_t ez43_reader_attributes(void *r) { return ((ez_reader *)r)->info->external_fa; }
int32_t ez43_reader_flags(void *r) { return ((ez_reader *)r)->info->flag; }
int32_t ez43_reader_open_entry(void *opaque) {
    ez_reader *r = opaque;
    return mz_zip_entry_read_open(r->handle, 0, r->password);
}
int32_t ez43_reader_read(void *r, void *b, int32_t n) { return mz_zip_entry_read(((ez_reader *)r)->handle, b, n); }
int32_t ez43_reader_close_entry(void *r) { return mz_zip_entry_read_close(((ez_reader *)r)->handle, NULL, NULL, NULL); }
void ez43_reader_delete(void *opaque) {
    ez_reader *r = opaque;
    if (r) {
        if (r->handle) { mz_zip_close(r->handle); mz_zip_delete(&r->handle); }
        if (r->stream) { mz_stream_close(r->stream); mz_stream_os_delete(&r->stream); }
        free(r);
    }
}
void *ez43_writer_open(const char *path, const char *password, int32_t level) {
    if (!password || !*password) return NULL;
    /* The Swift caller uses a private, randomly named staging directory. */
    int fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600);
    if (fd < 0) return NULL;
    close(fd);
    void *w = mz_zip_writer_create();
    if (!w) { unlink(path); return NULL; }
    mz_zip_writer_set_password(w, password);
    mz_zip_writer_set_compress_level(w, (int16_t)level);
    if (mz_zip_writer_open_file(w, path, 0, 0) != MZ_OK) {
        mz_zip_writer_delete(&w); unlink(path); return NULL;
    }
    return w;
}
int32_t ez43_writer_add(void *w, const char *source, const char *name, int32_t directory, int64_t limit) {
    mz_zip_file info = {0};
    info.filename = name; info.version_madeby = (3 << 8) | 63;
    info.flag = MZ_ZIP_FLAG_UTF8 | MZ_ZIP_FLAG_ENCRYPTED;
    info.compression_method = MZ_COMPRESS_METHOD_DEFLATE;
    info.aes_version = 2; info.aes_strength = MZ_AES_STRENGTH_256;
    info.external_fa = (uint32_t)(directory ? (S_IFDIR | 0700) : (S_IFREG | 0600)) << 16;
    int fd = -1;
    if (!directory) {
        fd = open(source, O_RDONLY | O_NOFOLLOW);
        struct stat st;
        if (fd < 0) return MZ_OPEN_ERROR;
        if (fstat(fd, &st) || !S_ISREG(st.st_mode) || st.st_size < 0 || st.st_size > limit) {
            close(fd); return MZ_DATA_ERROR;
        }
        info.uncompressed_size = st.st_size;
    }
    int32_t rc = mz_zip_writer_entry_open(w, &info);
    if (rc == MZ_OK) {
        uint8_t buffer[65536]; int64_t total = 0; ssize_t n;
        if (fd >= 0) {
            while ((n = read(fd, buffer, sizeof(buffer))) > 0) {
                if (n > limit - total) { rc = MZ_DATA_ERROR; break; }
                total += n;
                int32_t written = mz_zip_writer_entry_write(w, buffer, (int32_t)n);
                if (written != n) { rc = written < 0 ? written : MZ_WRITE_ERROR; break; }
            }
            if (n < 0 || total != info.uncompressed_size) rc = MZ_READ_ERROR;
        }
        int32_t end = mz_zip_writer_entry_close(w);
        if (rc == MZ_OK) rc = end;
    }
    if (fd >= 0) close(fd);
    return rc;
}
int32_t ez43_writer_close(void *w) {
    int32_t rc = mz_zip_writer_close(w);
    mz_zip_writer_delete(&w);
    return rc;
}
