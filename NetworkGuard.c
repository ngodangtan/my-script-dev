// NetworkGuard.c: keeps InjectionNext's code inside the app from reaching the network.
//
// hotreload-ios.sh compiles this into AutoReload.dylib, which is loaded into the
// app next to InjectionNext's iOSInjection bundle. Using dyld interposing, it
// wraps the socket and name-lookup functions. When the caller is InjectionNext's
// own code (the iOSInjection binary, which has SwiftTrace built in), only this Mac is allowed:
// loopback addresses (127.0.0.0/8, ::1), Unix sockets and the name "localhost".
// Anything else is refused and printed once:
//   🛡 Blocked InjectionNext: connect to 203.0.113.7:443 (only this Mac is allowed)
// The app's own calls (and its libraries') pass through unchanged.
//
// It identifies the caller by the return address, i.e. the image that called the
// function directly. InjectionNext calls these functions itself (it doesn't use
// URLSession), so this covers how it talks to the network. It is a safety net,
// not a sandbox: code running inside a process can always work around an
// in-process check. hotreload-ios.sh also checks the InjectionNext files against
// the published release's checksums before every launch.
//
// Environment (set by hotreload-ios.sh, passed to the app with SIMCTL_CHILD_):
//   HOTRELOAD_GUARD_DIR      folder whose code is guarded (the iOSInjection.bundle)
//   HOTRELOAD_NETWORK_GUARD  0 = off (troubleshooting only)
//   HOTRELOAD_GUARD_VERBOSE  1 = also print the connections that were allowed

#include <arpa/inet.h>
#include <dlfcn.h>
#include <errno.h>
#include <netdb.h>
#include <netinet/in.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/socket.h>
#include <sys/un.h>

#define DYLD_INTERPOSE(replacement, replacee) \
    __attribute__((used)) static const struct { const void *r; const void *e; } \
    interpose_##replacee __attribute__((section("__DATA,__interpose"))) = \
        { (const void *)(unsigned long)&replacement, (const void *)(unsigned long)&replacee };

static const char *guard_dir;   // NULL = guard off
static size_t guard_dir_len;
static int verbose;

__attribute__((constructor)) static void ng_init(void) {
    const char *off = getenv("HOTRELOAD_NETWORK_GUARD");
    if (off && strcmp(off, "0") == 0) {
        fprintf(stderr, "🛡 Network guard is off (HOTRELOAD_NETWORK_GUARD=0)\n");
        return;
    }
    const char *dir = getenv("HOTRELOAD_GUARD_DIR");
    guard_dir = (dir && *dir) ? dir : "/iOSInjection.bundle/";
    guard_dir_len = strlen(guard_dir);
    const char *v = getenv("HOTRELOAD_GUARD_VERBOSE");
    verbose = v && strcmp(v, "1") == 0;
}

// Was the function called directly by InjectionNext's code?
static int from_injection(const void *return_address) {
    if (!guard_dir) return 0;
    Dl_info info;
    if (!dladdr(return_address, &info) || !info.dli_fname) return 0;
    if (guard_dir[0] == '/' && guard_dir[guard_dir_len - 1] != '/') {
        // An absolute folder: the image must be inside it.
        return strncmp(info.dli_fname, guard_dir, guard_dir_len) == 0
            && info.dli_fname[guard_dir_len] == '/';
    }
    return strstr(info.dli_fname, guard_dir) != NULL;
}

static int is_loopback(const struct sockaddr *sa) {
    if (!sa) return 1;   // no address: an already-connected socket
    switch (sa->sa_family) {
        case AF_UNIX:
            return 1;
        case AF_INET: {
            const struct sockaddr_in *in = (const struct sockaddr_in *)sa;
            return (ntohl(in->sin_addr.s_addr) >> 24) == 127;
        }
        case AF_INET6: {
            const struct in6_addr *a = &((const struct sockaddr_in6 *)sa)->sin6_addr;
            if (IN6_IS_ADDR_LOOPBACK(a)) return 1;
            return IN6_IS_ADDR_V4MAPPED(a) && a->s6_addr[12] == 127;
        }
        default:
            return 0;
    }
}

static void describe(const struct sockaddr *sa, char *buf, size_t size) {
    char host[INET6_ADDRSTRLEN] = "?";
    if (!sa) { snprintf(buf, size, "(connected socket)"); return; }
    if (sa->sa_family == AF_INET) {
        const struct sockaddr_in *in = (const struct sockaddr_in *)sa;
        inet_ntop(AF_INET, &in->sin_addr, host, sizeof host);
        snprintf(buf, size, "%s:%d", host, ntohs(in->sin_port));
    } else if (sa->sa_family == AF_INET6) {
        const struct sockaddr_in6 *in6 = (const struct sockaddr_in6 *)sa;
        inet_ntop(AF_INET6, &in6->sin6_addr, host, sizeof host);
        snprintf(buf, size, "[%s]:%d", host, ntohs(in6->sin6_port));
    } else {
        snprintf(buf, size, "address family %d", sa->sa_family);
    }
}

// Prints each blocked destination once (InjectionNext may retry in a loop).
static void report(const char *what, const char *target, int blocked) {
    static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
    static char seen[32][128];
    static int count;
    char key[128];
    if (!blocked && !verbose) return;
    snprintf(key, sizeof key, "%c%s %s", blocked ? 'B' : 'A', what, target);
    pthread_mutex_lock(&lock);
    for (int i = 0; i < count; i++) {
        if (strcmp(seen[i], key) == 0) { pthread_mutex_unlock(&lock); return; }
    }
    if (count < 32) strcpy(seen[count++], key);
    pthread_mutex_unlock(&lock);
    if (blocked) {
        fprintf(stderr, "🛡 Blocked InjectionNext: %s %s (only this Mac is allowed)\n", what, target);
    } else {
        fprintf(stderr, "🛡 Allowed InjectionNext: %s %s\n", what, target);
    }
}

// Checks an address used by InjectionNext. Returns 1 if the call may go ahead.
static int allow_address(const char *what, const struct sockaddr *sa) {
    char target[96];
    int ok = is_loopback(sa);
    describe(sa, target, sizeof target);
    report(what, target, !ok);
    return ok;
}

static int is_local_name(const char *name) {
    if (!name) return 1;
    if (strcasecmp(name, "localhost") == 0 || strcmp(name, "::1") == 0) return 1;
    struct in_addr v4;
    return inet_pton(AF_INET, name, &v4) == 1 && (ntohl(v4.s_addr) >> 24) == 127;
}

static int allow_name(const char *what, const char *name) {
    int ok = is_local_name(name);
    report(what, name ? name : "(null)", !ok);
    return ok;
}

// MARK: - Wrappers

static int ng_connect(int fd, const struct sockaddr *addr, socklen_t len) {
    if (from_injection(__builtin_return_address(0)) && !allow_address("connect to", addr)) {
        errno = ECONNREFUSED;
        return -1;
    }
    return connect(fd, addr, len);
}
DYLD_INTERPOSE(ng_connect, connect)

static int ng_connectx(int fd, const sa_endpoints_t *endpoints, sae_associd_t associd,
                       unsigned int flags, const struct iovec *iov, unsigned int iovcnt,
                       size_t *len, sae_connid_t *connid) {
    if (from_injection(__builtin_return_address(0))
        && !allow_address("connect to", endpoints ? endpoints->sae_dstaddr : NULL)) {
        errno = ECONNREFUSED;
        return -1;
    }
    return connectx(fd, endpoints, associd, flags, iov, iovcnt, len, connid);
}
DYLD_INTERPOSE(ng_connectx, connectx)

static ssize_t ng_sendto(int fd, const void *buf, size_t len, int flags,
                         const struct sockaddr *addr, socklen_t addrlen) {
    if (from_injection(__builtin_return_address(0)) && addr && !allow_address("send to", addr)) {
        errno = EPERM;
        return -1;
    }
    return sendto(fd, buf, len, flags, addr, addrlen);
}
DYLD_INTERPOSE(ng_sendto, sendto)

static ssize_t ng_sendmsg(int fd, const struct msghdr *msg, int flags) {
    if (from_injection(__builtin_return_address(0)) && msg && msg->msg_name
        && !allow_address("send to", (const struct sockaddr *)msg->msg_name)) {
        errno = EPERM;
        return -1;
    }
    return sendmsg(fd, msg, flags);
}
DYLD_INTERPOSE(ng_sendmsg, sendmsg)

// A server socket bound to "any address" would accept connections from other
// machines. InjectionNext's sockets are moved to loopback instead.
static int ng_bind(int fd, const struct sockaddr *addr, socklen_t len) {
    if (addr && from_injection(__builtin_return_address(0)) && !is_loopback(addr)) {
        if (addr->sa_family == AF_INET && len >= sizeof(struct sockaddr_in)
            && ((const struct sockaddr_in *)addr)->sin_addr.s_addr == htonl(INADDR_ANY)) {
            struct sockaddr_in local = *(const struct sockaddr_in *)addr;
            local.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
            report("listen on all interfaces → moved to", "127.0.0.1", 0);
            return bind(fd, (const struct sockaddr *)&local, sizeof local);
        }
        if (addr->sa_family == AF_INET6 && len >= sizeof(struct sockaddr_in6)
            && IN6_IS_ADDR_UNSPECIFIED(&((const struct sockaddr_in6 *)addr)->sin6_addr)) {
            struct sockaddr_in6 local = *(const struct sockaddr_in6 *)addr;
            local.sin6_addr = in6addr_loopback;
            report("listen on all interfaces → moved to", "::1", 0);
            return bind(fd, (const struct sockaddr *)&local, sizeof local);
        }
        if (!allow_address("listen on", addr)) {
            errno = EADDRNOTAVAIL;
            return -1;
        }
    }
    return bind(fd, addr, len);
}
DYLD_INTERPOSE(ng_bind, bind)

// Looking up a name already sends it to a DNS server, so only local names are resolved.
static struct hostent *ng_gethostbyname(const char *name) {
    if (from_injection(__builtin_return_address(0)) && !allow_name("look up", name)) {
        h_errno = HOST_NOT_FOUND;
        return NULL;
    }
    return gethostbyname(name);
}
DYLD_INTERPOSE(ng_gethostbyname, gethostbyname)

static struct hostent *ng_gethostbyname2(const char *name, int af) {
    if (from_injection(__builtin_return_address(0)) && !allow_name("look up", name)) {
        h_errno = HOST_NOT_FOUND;
        return NULL;
    }
    return gethostbyname2(name, af);
}
DYLD_INTERPOSE(ng_gethostbyname2, gethostbyname2)

static int ng_getaddrinfo(const char *node, const char *service,
                          const struct addrinfo *hints, struct addrinfo **res) {
    if (from_injection(__builtin_return_address(0)) && !allow_name("look up", node)) {
        return EAI_NONAME;
    }
    return getaddrinfo(node, service, hints, res);
}
DYLD_INTERPOSE(ng_getaddrinfo, getaddrinfo)
