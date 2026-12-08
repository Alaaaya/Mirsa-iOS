#ifndef ENCRYPTED_ZIP43_H
#define ENCRYPTED_ZIP43_H
#include <stdint.h>
/* No function logs paths/passwords. Password pointers are borrowed, never persisted.
   Reader next returns 1 for an entry, 0 for EOF, negative for failure. */
void *ez43_reader_open(const char *archive, const char *password);
int32_t ez43_reader_next(void *reader);
const char *ez43_reader_name(void *reader);
int32_t ez43_reader_name_length(void *reader);
int64_t ez43_reader_size(void *reader);
uint32_t ez43_reader_attributes(void *reader);
int32_t ez43_reader_flags(void *reader);
int32_t ez43_reader_open_entry(void *reader);
int32_t ez43_reader_read(void *reader, void *buffer, int32_t length);
int32_t ez43_reader_close_entry(void *reader);
void ez43_reader_delete(void *reader);
void *ez43_writer_open(const char *archive, const char *password, int32_t level);
int32_t ez43_writer_add(void *writer, const char *source, const char *name, int32_t directory, int64_t limit);
int32_t ez43_writer_close(void *writer);
#endif
