// XCTestGuard.m: hides XCTest's classes from the app, as under ⌘R.
//
// hotreload-ios.sh compiles this into AutoReload.dylib, next to AutoReload.m and
// NetworkGuard.c. InjectionNext's iOSInjection bundle links XCTest (to inject
// test classes), so in an app launched by hotreload-ios XCTestCase exists. Apps
// commonly decide "I'm running unit tests" with
//     NSClassFromString("XCTestCase") != nil
// and then skip their start-up (SDKs, environment, analytics): under hotreload-ios
// that code never ran, and neither did a print added to it (DECISIONS.md D37).
//
// Using dyld interposing, NSClassFromString, objc_getClass and objc_lookUpClass
// return nil for names starting with XCT or XCUI unless the direct caller is
// InjectionNext's bundle or one of Xcode's XCTest libraries (identified by the
// return address, as NetworkGuard does). Everything else, including the app's
// own code and the code InjectionNext recompiles from it, gets nil, as it would
// without XCTest loaded. The first hidden lookup is printed once:
//   🔥 AutoReload: hid XCTestCase from the app (…)
//
// Environment (set by hotreload-ios.sh, passed to the app with SIMCTL_CHILD_):
//   HOTRELOAD_GUARD_DIR    InjectionNext's bundle folder (shared with NetworkGuard)
//   HOTRELOAD_XCTEST_DIR   the simulator platform's Developer folder (XCTest's libraries)
//   HOTRELOAD_HIDE_XCTEST  0 = off: the app sees XCTest's classes

#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <objc/runtime.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define DYLD_INTERPOSE(replacement, replacee) \
    __attribute__((used)) static const struct { const void *r; const void *e; } \
    interpose_##replacee __attribute__((section("__DATA,__interpose"))) = \
        { (const void *)(unsigned long)&replacement, (const void *)(unsigned long)&replacee };

static int hide = 1;
static const char *injection_dir = "/iOSInjection.bundle/";
static const char *xctest_dir = "/iPhoneSimulator.platform/Developer/";
// Set while a lookup that is allowed to see XCTest runs, so the calls it makes
// itself (NSClassFromString → objc_lookUpClass) aren't hidden again.
static __thread int revealing;

__attribute__((constructor)) static void xg_init(void) {
    const char *v = getenv("HOTRELOAD_HIDE_XCTEST");
    if (v && strcmp(v, "0") == 0) { hide = 0; return; }
    const char *d = getenv("HOTRELOAD_GUARD_DIR");
    if (d && *d) injection_dir = d;
    d = getenv("HOTRELOAD_XCTEST_DIR");
    if (d && *d) xctest_dir = d;
}

static int is_xctest_name(const char *name) {
    return name && (strncmp(name, "XCT", 3) == 0 || strncmp(name, "XCUI", 4) == 0);
}

// May the image at this return address see XCTest's classes?
static int may_see_xctest(const void *return_address) {
    Dl_info info;
    if (!dladdr(return_address, &info) || !info.dli_fname) return 1;   // unknown: don't interfere
    return strstr(info.dli_fname, injection_dir) != NULL
        || strstr(info.dli_fname, xctest_dir) != NULL;
}

static void report_hidden(const char *name) {
    static int reported;
    if (__atomic_exchange_n(&reported, 1, __ATOMIC_RELAXED)) return;
    fprintf(stderr, "🔥 AutoReload: hid %s from the app (XCTest is loaded only for InjectionNext), "
                    "so a \"running unit tests?\" check answers no, as under ⌘R. HOTRELOAD_HIDE_XCTEST=0 turns this off.\n",
            name);
}

// Returns 1 if the lookup of `name` by the caller at `ra` must answer nil.
static int must_hide(const char *name, const void *ra) {
    if (!hide || revealing || !is_xctest_name(name)) return 0;
    if (may_see_xctest(ra)) return 0;
    report_hidden(name);
    return 1;
}

static Class xg_NSClassFromString(NSString *name) {
    const void *ra = __builtin_return_address(0);
    if (hide && !revealing && name && ([name hasPrefix:@"XCT"] || [name hasPrefix:@"XCUI"])) {
        if (!may_see_xctest(ra)) { report_hidden(name.UTF8String); return Nil; }
        revealing++;
        Class c = NSClassFromString(name);
        revealing--;
        return c;
    }
    return NSClassFromString(name);
}
DYLD_INTERPOSE(xg_NSClassFromString, NSClassFromString)

static Class xg_objc_getClass(const char *name) {
    if (must_hide(name, __builtin_return_address(0))) return Nil;
    return objc_getClass(name);
}
DYLD_INTERPOSE(xg_objc_getClass, objc_getClass)

static Class xg_objc_lookUpClass(const char *name) {
    if (must_hide(name, __builtin_return_address(0))) return Nil;
    return objc_lookUpClass(name);
}
DYLD_INTERPOSE(xg_objc_lookUpClass, objc_lookUpClass)
