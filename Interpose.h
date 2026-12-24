// Interpose.h: dyld interposing, shared by NetworkGuard.c and XCTestGuard.m.
//
// DYLD_INTERPOSE(mine, theirs) makes dyld bind every other image's calls to
// `theirs` to `mine` instead. Calls made inside this dylib (e.g. `mine` calling
// `theirs`) still reach the original.
#ifndef HOTRELOAD_INTERPOSE_H
#define HOTRELOAD_INTERPOSE_H

#define DYLD_INTERPOSE(replacement, replacee) \
    __attribute__((used)) static const struct { const void *r; const void *e; } \
    interpose_##replacee __attribute__((section("__DATA,__interpose"))) = \
        { (const void *)(unsigned long)&replacement, (const void *)(unsigned long)&replacee };

#endif
