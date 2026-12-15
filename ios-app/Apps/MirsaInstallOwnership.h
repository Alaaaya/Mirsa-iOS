// Shared Swift/Rust install ownership. Included once, by main.m.
// No guest/global temporary directory lookup. All destructive access is fd-relative.
#ifndef MIRSA_INSTALL_OWNERSHIP_H
#define MIRSA_INSTALL_OWNERSHIP_H
#include <sys/file.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <dirent.h>
#include <stdint.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <errno.h>
#include <limits.h>
#ifdef __APPLE__
#include <sys/sysctl.h>
#endif

extern int MirsaHostHomeDupFD(void);
extern const char *MirsaHostHomePath(void);
#define MI_ANCHOR ".mirsa-install-owned-v1"
#define MI_MAX_ENTRIES 200000
typedef struct {
    uint64_t magic, home_dev, home_ino, anchor_dev, anchor_ino, op_dev, op_ino;
    uint64_t lease_dev, lease_ino, data_dev, data_ino, pid, boot_sec, boot_usec, nonce[2];
    char operation[32];
} MIReceipt;
typedef struct {
    int home, anchor, op, lease;
    char name[48], path[PATH_MAX];
    MIReceipt receipt;
} MIWorkspace;
static int mi_same(struct stat a, struct stat b) {
    return a.st_dev == b.st_dev && a.st_ino == b.st_ino;
}
static int mi_private(int fd, int directory, struct stat *s) {
    return !fstat(fd,s) && (directory ? S_ISDIR(s->st_mode) : S_ISREG(s->st_mode))
        && s->st_uid == geteuid() && !(s->st_mode & 0077) && (directory || s->st_nlink == 1);
}
static int mi_dir(int parent, const char *name) {
    int fd = openat(parent,name,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
    struct stat s;
    if (fd >= 0 && !mi_private(fd,1,&s)) { close(fd); return -1; }
    return fd;
}
static int mi_anchor(int home) {
    if (mkdirat(home,MI_ANCHOR,0700) && errno != EEXIST) return -1;
    return mi_dir(home,MI_ANCHOR);
}
static int mi_bound(MIWorkspace *w) {
    int home = MirsaHostHomeDupFD();
    struct stat h,a,o,d,n,l;
    int ok = home >= 0 && !fstat(home,&h) &&
        h.st_dev == w->receipt.home_dev && h.st_ino == w->receipt.home_ino &&
        !fstat(w->anchor,&a) && !fstatat(home,MI_ANCHOR,&n,AT_SYMLINK_NOFOLLOW) && mi_same(a,n) &&
        a.st_dev == w->receipt.anchor_dev && a.st_ino == w->receipt.anchor_ino &&
        !fstat(w->op,&o) && !fstatat(w->anchor,w->name,&n,AT_SYMLINK_NOFOLLOW) && mi_same(o,n) &&
        o.st_dev == w->receipt.op_dev && o.st_ino == w->receipt.op_ino &&
        !fstat(w->lease,&l) && !fstatat(w->op,"lease",&n,AT_SYMLINK_NOFOLLOW) && mi_same(l,n) &&
        l.st_dev == w->receipt.lease_dev && l.st_ino == w->receipt.lease_ino;
    if (home >= 0) close(home);
    if (!ok) return 0;
    if (fstatat(w->op,"data",&d,AT_SYMLINK_NOFOLLOW))
        return errno == ENOENT; // deletion completed before receipt retirement
    return S_ISDIR(d.st_mode) && d.st_dev == w->receipt.data_dev && d.st_ino == w->receipt.data_ino;
}
// Bounded no-follow descent. Links are unlinked, never dereferenced. A changed
// inode/mount or an exhausted budget leaves the receipt for a later safe retry.
static int mi_empty(int fd, unsigned depth, unsigned *budget, dev_t dev) {
    if (depth > 64) return -1;
    int scan = openat(fd,".",O_RDONLY|O_DIRECTORY|O_CLOEXEC);
    DIR *dir = scan >= 0 ? fdopendir(scan) : NULL;
    if (!dir) { if (scan >= 0) close(scan); return -1; }
    int result = 0;
    for (;;) {
        errno = 0; struct dirent *e = readdir(dir);
        if (!e) { if (errno) result = -1; break; }
        if (!strcmp(e->d_name,".") || !strcmp(e->d_name,"..")) continue;
        if (!*budget) { result = -1; break; }
        --*budget;
        struct stat s,n;
        if (fstatat(fd,e->d_name,&s,AT_SYMLINK_NOFOLLOW) || s.st_dev != dev) { result=-1; break; }
        if (S_ISDIR(s.st_mode)) {
            int child = openat(fd,e->d_name,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
            if (child < 0) { result=-1; break; }
            int ok = !fstat(child,&n) && mi_same(s,n) && !mi_empty(child,depth+1,budget,dev);
            close(child);
            if (!ok || fstatat(fd,e->d_name,&n,AT_SYMLINK_NOFOLLOW) || !mi_same(s,n) ||
                unlinkat(fd,e->d_name,AT_REMOVEDIR)) { result=-1; break; }
        } else if (unlinkat(fd,e->d_name,0)) { result=-1; break; }
    }
    closedir(dir); return result;
}
static int mi_clean(MIWorkspace *w, unsigned *budget) {
    if (!mi_bound(w)) return -1;
    struct stat s;
    if (!fstatat(w->op,"data",&s,AT_SYMLINK_NOFOLLOW)) {
        int data = openat(w->op,"data",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
        struct stat n;
        int ok = data >= 0 && !fstat(data,&n) && mi_same(s,n) && !mi_empty(data,0,budget,s.st_dev);
        if (data >= 0) close(data);
        if (!ok || !mi_bound(w) || unlinkat(w->op,"data",AT_REMOVEDIR) || fsync(w->op)) return -1;
    } else if (errno != ENOENT) return -1;
    // Ownership is retired only once the registered payload inode is gone.
    if (unlinkat(w->op,"receipt",0) || fsync(w->op)) return -1;
    if (unlinkat(w->op,"lease",0)) return -1;
    if (unlinkat(w->anchor,w->name,AT_REMOVEDIR)) return -1;
    return fsync(w->anchor);
}
static void mi_close(MIWorkspace *w) {
    if (w->lease >= 0) close(w->lease);
    if (w->op >= 0) close(w->op);
    if (w->anchor >= 0) close(w->anchor);
    if (w->home >= 0) close(w->home);
}
void *MirsaInstallOwnedCreate(const char *operation) {
    if (!operation || (strcmp(operation,"swift-self") && strcmp(operation,"rust-install"))) return NULL;
    MIWorkspace *w = calloc(1,sizeof(*w));
    if (!w) return NULL;
    w->home=w->anchor=w->op=w->lease=-1;
    w->home=MirsaHostHomeDupFD();
    if (w->home < 0 || (w->anchor=mi_anchor(w->home)) < 0) goto fail;
    unsigned char random[16];
    if (getentropy(random,sizeof(random))) goto fail;
    strcpy(w->name,"op-");
    for (unsigned i=0;i<sizeof(random);i++) snprintf(w->name+3+2*i,3,"%02x",random[i]);
    if (mkdirat(w->anchor,w->name,0700) || (w->op=mi_dir(w->anchor,w->name)) < 0) goto fail;
    w->lease=openat(w->op,"lease",O_RDWR|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);
    if (w->lease < 0 || flock(w->lease,LOCK_EX|LOCK_NB)) goto fail;
    if (mkdirat(w->op,"data",0700)) goto fail;
    struct stat h,a,o,d,l;
    if (fstat(w->lease,&l) || fstat(w->home,&h) || fstat(w->anchor,&a) || fstat(w->op,&o) ||
        fstatat(w->op,"data",&d,AT_SYMLINK_NOFOLLOW)) goto fail;
    w->receipt=(MIReceipt){.magic=0x4d49524f574e3031ULL,
        .home_dev=h.st_dev,.home_ino=h.st_ino,.anchor_dev=a.st_dev,.anchor_ino=a.st_ino,
        .op_dev=o.st_dev,.op_ino=o.st_ino,.lease_dev=l.st_dev,.lease_ino=l.st_ino,.data_dev=d.st_dev,.data_ino=d.st_ino,.pid=(uint64_t)getpid()};
    memcpy(w->receipt.nonce,random,16);
    strcpy(w->receipt.operation,operation);
#ifdef __APPLE__
    struct timeval boot; size_t len=sizeof(boot); int mib[2]={CTL_KERN,KERN_BOOTTIME};
    if (sysctl(mib,2,&boot,&len,NULL,0)) goto fail;
    w->receipt.boot_sec=boot.tv_sec; w->receipt.boot_usec=boot.tv_usec;
#else
    // Fixture metadata, never an iOS anchor bypass. Kernel lock is the liveness proof.
    w->receipt.boot_sec=1;
#endif
    int receipt=openat(w->op,"receipt.new",O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);
    if (receipt < 0) goto fail;
    int saved = write(receipt,&w->receipt,sizeof(w->receipt)) == sizeof(w->receipt) && !fsync(receipt);
    close(receipt);
    if (!saved || renameat(w->op,"receipt.new",w->op,"receipt") || fsync(w->op) || fsync(w->anchor) || fsync(w->home)) goto fail;
    const char *home=MirsaHostHomePath();
    if (!home || snprintf(w->path,sizeof(w->path),"%s/%s/%s/data",home,MI_ANCHOR,w->name) >= (int)sizeof(w->path) ||
        !mi_bound(w)) goto fail;
    return w;
fail:
    // An incompletely registered directory is deliberately not inferred as owned.
    mi_close(w); free(w); return NULL;
}
const char *MirsaInstallOwnedPath(void *handle) {
    MIWorkspace *w=handle; return w && mi_bound(w) ? w->path : NULL;
}
int MirsaInstallOwnedFinish(void *handle) {
    MIWorkspace *w=handle; if (!w) return -1;
    unsigned budget=MI_MAX_ENTRIES;
    int result=mi_clean(w,&budget);
    mi_close(w); free(w); return result;
}
int MirsaInstallOwnedRecover(void) {
    MIWorkspace base={.home=-1,.anchor=-1,.op=-1,.lease=-1};
    base.home=MirsaHostHomeDupFD();
    if (base.home < 0) return -1;
    base.anchor=mi_anchor(base.home);
    if (base.anchor < 0) { mi_close(&base); return -1; }
    int scan=openat(base.anchor,".",O_RDONLY|O_DIRECTORY|O_CLOEXEC);
    DIR *dir=scan>=0 ? fdopendir(scan) : NULL;
    if (!dir) { if(scan>=0)close(scan); mi_close(&base); return -1; }
    unsigned count=0, budget=MI_MAX_ENTRIES; int failed=0; struct dirent *e;
    while ((e=readdir(dir))) {
        if (++count>256) { failed++; break; }
        if (strlen(e->d_name)!=35 || strncmp(e->d_name,"op-",3) ||
            strspn(e->d_name+3,"0123456789abcdef")!=32) continue;
        MIWorkspace w=base; w.op=w.lease=-1; strcpy(w.name,e->d_name);
        w.op=mi_dir(w.anchor,w.name);
        if (w.op<0) continue;
        w.lease=openat(w.op,"lease",O_RDWR|O_NOFOLLOW|O_CLOEXEC);
        struct stat ls,rs;
        if (w.lease<0 || !mi_private(w.lease,0,&ls) || flock(w.lease,LOCK_EX|LOCK_NB)) goto next;
        int fd=openat(w.op,"receipt",O_RDONLY|O_NOFOLLOW|O_CLOEXEC);
        if (fd<0) goto next;
        int valid=mi_private(fd,0,&rs) && rs.st_size==sizeof(MIReceipt) &&
            read(fd,&w.receipt,sizeof(w.receipt))==sizeof(w.receipt);
        close(fd);
        if (!valid || w.receipt.magic!=0x4d49524f574e3031ULL ||
            (!memchr(w.receipt.operation,0,sizeof(w.receipt.operation))) ||
            (strcmp(w.receipt.operation,"swift-self") && strcmp(w.receipt.operation,"rust-install")) ||
            !w.receipt.pid || !w.receipt.boot_sec) goto next;
        char expected[36]="op-";
        const unsigned char *nonce=(const unsigned char *)w.receipt.nonce;
        for (unsigned i=0;i<16;i++) snprintf(expected+3+2*i,3,"%02x",nonce[i]);
        if (strcmp(expected,w.name)) goto next;
        // No age or PID-reuse guess. An exclusive kernel lease must be acquired;
        // an ongoing installer keeps this exact open inode locked until all reads end.
        if (mi_clean(&w,&budget)) failed++;
next:
        if (w.lease>=0) close(w.lease);
        close(w.op);
    }
    closedir(dir); mi_close(&base); return failed ? -1 : 0;
}

#ifdef MIRSA_INSTALL_OWNERSHIP_TEST
#include <assert.h>
#include <sys/wait.h>
static char home_path[PATH_MAX]; static int home_fd=-1; static struct stat home_identity;
int MirsaHostHomeDupFD(void) {
    struct stat named,current;
    if (home_fd<0 || lstat(home_path,&named) || fstat(home_fd,&current) || !mi_same(named,home_identity) || !mi_same(current,home_identity)) return -1;
    return dup(home_fd);
}
const char *MirsaHostHomePath(void) { int fd=MirsaHostHomeDupFD(); if(fd<0)return NULL; close(fd); return home_path; }
int main(int argc,char **argv) {
    assert(argc>=3); assert(realpath(argv[1],home_path));
    home_fd=open(home_path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC); assert(home_fd>=0); assert(!fstat(home_fd,&home_identity));
    if (!strcmp(argv[2],"recover")) { printf("%d\n",MirsaInstallOwnedRecover()); return 0; }
    if (!strcmp(argv[2],"root-replace")) {
        MIWorkspace *w=MirsaInstallOwnedCreate("rust-install"); assert(w);
        char old[PATH_MAX]; snprintf(old,sizeof(old),"%s-old",home_path);
        assert(!rename(home_path,old)); assert(!mkdir(home_path,0700));
        assert(MirsaInstallOwnedFinish(w)==-1); return 0;
    }
    MIWorkspace *w=MirsaInstallOwnedCreate(argc>3 ? argv[3]:"rust-install"); assert(w);
    const char *path=MirsaInstallOwnedPath(w); assert(path);
    puts(path); fflush(stdout);
    if (!strcmp(argv[2],"allocate")) _exit(0);
    int data=openat(w->op,"data",O_RDONLY|O_DIRECTORY|O_NOFOLLOW); assert(data>=0);
    if (!strcmp(argv[2],"copy")) {
        int f=openat(data,"source.partial",O_WRONLY|O_CREAT,0600); assert(f>=0); assert(write(f,"partial",7)==7); close(f); _exit(0);
    }
    assert(!mkdirat(data,"Owned.app",0700));
    int app=openat(data,"Owned.app",O_RDONLY|O_DIRECTORY|O_NOFOLLOW); assert(app>=0);
    int f=openat(app,"executable",O_WRONLY|O_CREAT,0600); assert(f>=0); assert(write(f,"payload",7)==7); close(f);
    if (!strcmp(argv[2],"upload")) _exit(0);
    // Handoff fixture represents the proven awaited AFC call boundary, not a device run.
    if (!strcmp(argv[2],"handoff")) _exit(0);
    if (!strcmp(argv[2],"live")) {
        int status; pid_t pid=fork(); assert(pid>=0);
        if (!pid) { execl(argv[0],argv[0],argv[1],"recover",NULL); _exit(99); }
        assert(waitpid(pid,&status,0)==pid && WIFEXITED(status) && WEXITSTATUS(status)==0);
        assert(!faccessat(app,"executable",F_OK,0));
        assert(!MirsaInstallOwnedRecover()); assert(!faccessat(app,"executable",F_OK,0));
    }
    close(app); close(data);
    assert(!MirsaInstallOwnedFinish(w)); return 0;
}

#endif
#endif
