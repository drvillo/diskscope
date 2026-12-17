#include "DarwinWalk.h"
#include <sys/attr.h>
#include <sys/mount.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/vnode.h>
#include <unistd.h>
#include <fcntl.h>
#include <dirent.h>
#include <errno.h>
#include <stdlib.h>
#include <string.h>

#define COMMON (ATTR_BULK_REQUIRED | ATTR_CMN_ERROR | ATTR_CMN_OBJTYPE | ATTR_CMN_MODTIME | ATTR_CMN_FLAGS | ATTR_CMN_FILEID)
#define FILES (ATTR_FILE_LINKCOUNT | ATTR_FILE_TOTALSIZE | ATTR_FILE_ALLOCSIZE)
static const struct attrlist request = {
    .bitmapcount = ATTR_BIT_MAP_COUNT, .commonattr = COMMON,
    .dirattr = ATTR_DIR_MOUNTSTATUS, .fileattr = FILES
};

static int component(const uint8_t *name, size_t n) {
    return n && !memchr(name, '/', n) && !memchr(name, 0, n) &&
        !(n == 1 && name[0] == '.') && !(n == 2 && !memcmp(name, "..", 2));
}

// Packed Darwin attributes have four-byte field alignment, even for off_t.
// Never interpret an unaligned buffer as a struct.
int dw_decode(const uint8_t *bytes, size_t count, DWEntry *e) {
    uint32_t size;
    if (count < sizeof size) return -EIO;
    memcpy(&size, bytes, sizeof size);
    if (size > count || size < 4 || size % 4 || size > 65536) return -EIO;
    size_t pos = 4;
#define TAKE(field) do { if (sizeof(field) > size - pos) return -EIO; \
    memcpy(&(field), bytes + pos, sizeof(field)); pos += sizeof(field); } while (0)
    attribute_set_t a;
    TAKE(a);
    if ((a.commonattr & ~COMMON) || a.volattr || a.forkattr ||
        (a.dirattr & ~ATTR_DIR_MOUNTSTATUS) || (a.fileattr & ~FILES)) return -EIO;
    *e = (DWEntry){0};
    if (a.commonattr & ATTR_CMN_ERROR) TAKE(e->error);
    if (!(a.commonattr & ATTR_CMN_NAME)) return e->error ? (int)size : -EIO;
    size_t base = pos;
    attrreference_t ref;
    TAKE(ref);
    if (a.commonattr & ATTR_CMN_OBJTYPE) TAKE(e->type);
    if (a.commonattr & ATTR_CMN_MODTIME) {
        struct timespec time;
        TAKE(time);
        e->modified = time.tv_sec;
    }
    if (a.commonattr & ATTR_CMN_FLAGS) TAKE(e->flags);
    if (a.commonattr & ATTR_CMN_FILEID) TAKE(e->id);
    if (a.dirattr & ATTR_DIR_MOUNTSTATUS) TAKE(e->mount);
    if (a.fileattr & ATTR_FILE_LINKCOUNT) TAKE(e->links);
    if (a.fileattr & ATTR_FILE_TOTALSIZE) TAKE(e->logical);
    if (a.fileattr & ATTR_FILE_ALLOCSIZE) TAKE(e->allocated);
#undef TAKE
    if (ref.attr_dataoffset < 0 || (size_t)ref.attr_dataoffset > size - base) return -EIO;
    size_t start = base + ref.attr_dataoffset;
    if (start < pos || !ref.attr_length || ref.attr_length > size - start) return -EIO;
    e->name = bytes + start;
    e->length = ref.attr_length - 1;
    if (e->name[e->length] || !component(e->name, e->length)) return -EIO;
    unsigned required = ATTR_CMN_FLAGS | ATTR_CMN_FILEID | ATTR_CMN_OBJTYPE;
    if (!e->error && ((a.commonattr & required) != required ||
        (e->type == VDIR && !a.dirattr) ||
        (e->type == VREG && (a.fileattr != FILES || !e->links ||
            e->logical > INT64_MAX || e->allocated > INT64_MAX)))) e->error = ENODATA;
    return (int)size;
}

struct DWStream {
    int fd, remaining, started;
    DIR *dir;
    size_t offset;
    _Alignas(8) uint8_t buffer[65536];
};

int dw_policy(void) {
    if (setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD,
                       IOPOL_MATERIALIZE_DATALESS_FILES_OFF)) return errno;
    if (setiopolicy_np(IOPOL_TYPE_VFS_TRIGGER_RESOLVE, IOPOL_SCOPE_PROCESS,
                       IOPOL_VFS_TRIGGER_RESOLVE_OFF)) return errno;
    return 0;
}

static int real_device(int fd, int32_t *dev) {
    struct attrlist attrs = {.bitmapcount = ATTR_BIT_MAP_COUNT, .commonattr = ATTR_CMN_DEVID};
    struct { uint32_t length; dev_t device; } result;
    if (fgetattrlist(fd, &attrs, &result, sizeof result, FSOPT_RETURN_REALDEV)) return errno;
    if (result.length != sizeof result) return EIO;
    *dev = result.device;
    return 0;
}

#define OPEN_FLAGS (O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW_ANY)
static int open_directory(const char *path) {
    if (*path != '/') { errno = EINVAL; return -1; }
    int fd = open(path, OPEN_FLAGS);
    if (fd >= 0 || errno != ENAMETOOLONG) return fd;
    char *copy = strdup(path);
    if (!copy) return -1;
    fd = open("/", OPEN_FLAGS);
    char *cursor = copy, *part;
    while (fd >= 0 && (part = strsep(&cursor, "/"))) {
        if (!*part) continue;
        int next = openat(fd, part, OPEN_FLAGS);
        int error = errno;
        close(fd);
        errno = error;
        fd = next;
    }
    int error = errno;
    free(copy);
    errno = error;
    return fd;
}

static int use_readdir(DWStream *s) {
    int fresh = openat(s->fd, ".", OPEN_FLAGS);
    if (fresh < 0) return errno;
    s->dir = fdopendir(fresh);
    if (!s->dir) { int err = errno; close(fresh); return err; }
    return 0;
}

int dw_open(const uint8_t *path, uint64_t expected, int32_t device, int fallback,
            DWStream **out, uint64_t *id, int32_t *actual) {
    int fd = open_directory((const char *)path);
    if (fd < 0) return errno;
    struct stat st;
    struct statfs fs;
    int err = real_device(fd, actual);
    if (!err && (fstat(fd, &st) || fstatfs(fd, &fs))) err = errno;
    if (!err && !(fs.f_flags & MNT_LOCAL)) err = EXDEV;
    if (!err && (st.st_flags & SF_DATALESS)) err = ENODATA;
    if (!err && expected && (st.st_ino != expected || *actual != device)) err = ESTALE;
    if (err) { close(fd); return err; }
    DWStream *s = calloc(1, sizeof *s);
    if (!s) { close(fd); return ENOMEM; }
    *id = st.st_ino;
    s->fd = fd;
    if (fallback && (err = use_readdir(s))) { dw_close(s); return err; }
    *out = s;
    return 0;
}

int dw_fallback(DWStream *s) { return s->dir != NULL; }

static void metadata(int fd, DWEntry *e) {
    e->approximate = 1;
    struct stat st;
    if (fstatat(fd, (const char *)e->name, &st, AT_SYMLINK_NOFOLLOW)) {
        e->error = errno;
        return;
    }
    e->id = st.st_ino;
    e->flags = st.st_flags;
    e->modified = st.st_mtime;
    e->links = st.st_nlink;
    e->logical = e->allocated = 0;
    e->error = 0;
    if (S_ISDIR(st.st_mode)) {
        e->type = VDIR;
        struct attrlist a = {.bitmapcount = ATTR_BIT_MAP_COUNT,
            .commonattr = ATTR_CMN_RETURNED_ATTRS, .dirattr = ATTR_DIR_MOUNTSTATUS};
        struct { uint32_t length; attribute_set_t returned; uint32_t mount; } r;
        if (getattrlistat(fd, (const char *)e->name, &a, &r, sizeof r, FSOPT_NOFOLLOW))
            e->error = errno;
        else if (r.length != sizeof r || !r.returned.dirattr) e->error = ESTALE;
        else e->mount = r.mount;
    } else if (S_ISREG(st.st_mode)) {
        e->type = VREG;
        if (st.st_size < 0 || st.st_blocks < 0 || (uint64_t)st.st_blocks > UINT64_MAX / 512)
            e->error = EOVERFLOW;
        else { e->logical = st.st_size; e->allocated = (uint64_t)st.st_blocks * 512; }
    } else e->type = S_ISLNK(st.st_mode) ? VLNK : VNON;
}

int dw_next(DWStream *s, DWEntry *e) {
    if (!s->dir && !s->remaining) {
        struct attrlist a = request;
        int n = getattrlistbulk(s->fd, &a, s->buffer, sizeof s->buffer, 0);
        if (!n) return 0;
        if (n < 0) {
            if (s->started || (errno != EINVAL && errno != ENOTSUP && errno != ENOSYS))
                return -errno;
            int err = use_readdir(s);
            if (err) return -err;
        } else {
            s->started = 1;
            s->remaining = n;
            s->offset = 0;
        }
    }
    if (s->dir) {
        for (;;) {
            errno = 0;
            struct dirent *d = readdir(s->dir);
            if (!d) return -errno;
            if (!strcmp(d->d_name, ".") || !strcmp(d->d_name, "..")) continue;
            *e = (DWEntry){.name = (const uint8_t *)d->d_name, .length = d->d_namlen};
            if (!component(e->name, e->length)) return -EIO;
            metadata(s->fd, e);
            return 1;
        }
    }
    int len = dw_decode(s->buffer + s->offset, sizeof s->buffer - s->offset, e);
    if (len < 0 || len % 8) return -EIO;
    s->offset += len;
    s->remaining--;
    if (e->error == ENODATA && e->name) metadata(s->fd, e);
    return 1;
}

void dw_close(DWStream *s) {
    if (s->dir) closedir(s->dir);
    close(s->fd);
    free(s);
}

int dw_validate(const uint8_t *path, uint64_t id, int32_t device, int directory) {
    int fd = open((const char *)path, O_EVTONLY | O_NOFOLLOW_ANY | O_CLOEXEC);
    if (fd < 0) return 0;
    struct stat st;
    int32_t actual;
    int ok = !real_device(fd, &actual) && actual == device && !fstat(fd, &st) &&
        st.st_ino == id && !(st.st_flags & SF_DATALESS) &&
        (directory ? S_ISDIR(st.st_mode) : S_ISREG(st.st_mode));
    close(fd);
    return ok;
}
