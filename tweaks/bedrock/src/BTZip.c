// A small zip writer (deflate, no zip64) for exporting a world as .mcworld. AGPL-3.0.
#include "BTZip.h"
#include <dirent.h>
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <zlib.h>

#define CHUNK (64 * 1024)
#define UTF8_NAMES 0x0800

typedef struct { char *name; uint32_t crc, packed, size, offset; } Entry;
typedef struct {
    FILE *out;
    Entry *entries;
    size_t count, capacity;
    char *error;
    size_t errorLength;
} Zip;

static int fail(Zip *zip, const char *what, const char *path) {
    snprintf(zip->error, zip->errorLength, "%s: %s", what, path);
    return -1;
}

static void put16(FILE *f, uint16_t v) { fputc(v & 0xff, f); fputc(v >> 8, f); }
static void put32(FILE *f, uint32_t v) { put16(f, v & 0xffff); put16(f, v >> 16); }

static int addFile(Zip *zip, const char *path, const char *name) {
    if (zip->count >= 0xffff) return fail(zip, "too many files for a zip", path);
    off_t start = ftello(zip->out);
    if (start < 0 || (uint64_t)start >= 0xffffffffULL) return fail(zip, "world is larger than 4 GB", path);
    FILE *in = fopen(path, "rb");
    if (!in) return fail(zip, "can't read", path);

    uint16_t nameLength = (uint16_t)strlen(name);
    put32(zip->out, 0x04034b50); put16(zip->out, 20); put16(zip->out, UTF8_NAMES); put16(zip->out, 8);
    put16(zip->out, 0); put16(zip->out, 0x21); // 1980-01-01
    put32(zip->out, 0); put32(zip->out, 0); put32(zip->out, 0); // crc and sizes, patched below
    put16(zip->out, nameLength); put16(zip->out, 0);
    fwrite(name, 1, nameLength, zip->out);

    z_stream stream = {0};
    if (deflateInit2(&stream, Z_BEST_SPEED, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY) != Z_OK) {
        fclose(in);
        return fail(zip, "compression failed", path);
    }
    static unsigned char input[CHUNK], output[CHUNK]; // one export at a time
    uint64_t size = 0, packed = 0;
    uLong crc = crc32(0, NULL, 0);
    int flush, status = 0;
    do {
        size_t read = fread(input, 1, CHUNK, in);
        if (ferror(in)) { status = fail(zip, "can't read", path); break; }
        flush = feof(in) ? Z_FINISH : Z_NO_FLUSH;
        size += read;
        crc = crc32(crc, input, (uInt)read);
        stream.next_in = input;
        stream.avail_in = (uInt)read;
        do {
            stream.next_out = output;
            stream.avail_out = CHUNK;
            deflate(&stream, flush);
            size_t have = CHUNK - stream.avail_out;
            packed += have;
            if (fwrite(output, 1, have, zip->out) != have) status = fail(zip, "out of space writing", path);
        } while (status == 0 && stream.avail_out == 0);
    } while (status == 0 && flush != Z_FINISH);
    deflateEnd(&stream);
    fclose(in);
    if (status) return status;
    if (size >= 0xffffffffULL || packed >= 0xffffffffULL) return fail(zip, "file is larger than 4 GB", path);

    off_t end = ftello(zip->out);
    if (fseeko(zip->out, start + 14, SEEK_SET)) return fail(zip, "can't write", path);
    put32(zip->out, (uint32_t)crc); put32(zip->out, (uint32_t)packed); put32(zip->out, (uint32_t)size);
    if (fseeko(zip->out, end, SEEK_SET)) return fail(zip, "can't write", path);

    if (zip->count == zip->capacity) {
        size_t capacity = zip->capacity ? zip->capacity * 2 : 64;
        Entry *grown = realloc(zip->entries, capacity * sizeof(Entry));
        if (!grown) return fail(zip, "out of memory", path);
        zip->entries = grown;
        zip->capacity = capacity;
    }
    zip->entries[zip->count++] = (Entry){strdup(name), (uint32_t)crc, (uint32_t)packed, (uint32_t)size, (uint32_t)start};
    return 0;
}

static int addDirectory(Zip *zip, const char *path, const char *prefix, int depth) {
    if (depth > 32) return fail(zip, "folders nested too deeply", path);
    DIR *directory = opendir(path);
    if (!directory) return fail(zip, "can't open", path);
    int status = 0;
    struct dirent *item;
    while (status == 0 && (item = readdir(directory))) {
        if (!strcmp(item->d_name, ".") || !strcmp(item->d_name, "..")) continue;
        char *child = NULL, *name = NULL;
        if (asprintf(&child, "%s/%s", path, item->d_name) < 0 || asprintf(&name, "%s%s", prefix, item->d_name) < 0) {
            status = fail(zip, "out of memory", path);
        } else {
            struct stat info;
            if (lstat(child, &info)) status = fail(zip, "can't read", child);
            else if (S_ISREG(info.st_mode)) status = addFile(zip, child, name);
            else if (S_ISDIR(info.st_mode)) {
                char *inner = NULL;
                if (asprintf(&inner, "%s/", name) < 0) status = fail(zip, "out of memory", child);
                else status = addDirectory(zip, child, inner, depth + 1);
                free(inner);
            } // symlinks and the rest are left out
        }
        free(child);
        free(name);
    }
    closedir(directory);
    return status;
}

static int writeIndex(Zip *zip, const char *output) {
    off_t start = ftello(zip->out);
    for (size_t i = 0; i < zip->count; i++) {
        Entry *e = &zip->entries[i];
        uint16_t nameLength = (uint16_t)strlen(e->name);
        put32(zip->out, 0x02014b50); put16(zip->out, 20); put16(zip->out, 20); put16(zip->out, UTF8_NAMES); put16(zip->out, 8);
        put16(zip->out, 0); put16(zip->out, 0x21);
        put32(zip->out, e->crc); put32(zip->out, e->packed); put32(zip->out, e->size);
        put16(zip->out, nameLength); put16(zip->out, 0); put16(zip->out, 0); put16(zip->out, 0); put16(zip->out, 0);
        put32(zip->out, 0); put32(zip->out, e->offset);
        fwrite(e->name, 1, nameLength, zip->out);
    }
    off_t end = ftello(zip->out);
    if (start < 0 || end < 0 || (uint64_t)end >= 0xffffffffULL) return fail(zip, "world is larger than 4 GB", output);
    put32(zip->out, 0x06054b50); put16(zip->out, 0); put16(zip->out, 0);
    put16(zip->out, (uint16_t)zip->count); put16(zip->out, (uint16_t)zip->count);
    put32(zip->out, (uint32_t)(end - start)); put32(zip->out, (uint32_t)start); put16(zip->out, 0);
    return ferror(zip->out) ? fail(zip, "out of space writing", output) : 0;
}

int BTTZipDirectory(const char *directory, const char *output, char *error, size_t errorLength) {
    Zip zip = {.error = error, .errorLength = errorLength};
    zip.out = fopen(output, "wb");
    if (!zip.out) return fail(&zip, "can't create", output);
    int status = addDirectory(&zip, directory, "", 0);
    if (status == 0) status = writeIndex(&zip, output);
    if (fclose(zip.out) && status == 0) status = fail(&zip, "out of space writing", output);
    for (size_t i = 0; i < zip.count; i++) free(zip.entries[i].name);
    free(zip.entries);
    if (status) remove(output);
    return status;
}
