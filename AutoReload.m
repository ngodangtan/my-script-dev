// AutoReload.m: development helper for InjectionNext hot reload.
//
// hotreload-ios.sh compiles this into a small simulator dylib and loads it into the
// app with DYLD_INSERT_LIBRARIES, next to InjectionNext's iOSInjection bundle.
// The app target never links or contains it.
//
// InjectionNext swaps in new code but can't know what to re-run to redraw the UI.
// After every injection this helper rebuilds the screen on top: it removes the
// view controller's subviews, gives every view property that has an initial
// value (`private let button = PrimaryButton(title: "Sign In")`) a new instance
// made by the newest code, and runs viewDidLoad/viewWillAppear/viewDidAppear
// again. Because it reacts to every injection, saving any file (a view
// controller, a view model, a cell, ...) refreshes the visible screen.
//
// The new instances matter: the old ones still hold what the last viewDidLoad
// put in them (a scroll view keeps its old content stack and constraints), so
// running viewDidLoad on them again stacks a second layout on top of the first,
// and a changed initial value (a new button title) would never show (D33).
//
// Before re-binding, it replaces the view controller's RxSwift `disposeBag` with
// a new one. Releasing the old bag disposes the old subscriptions. Otherwise they
// would stay alive and keep running the old code, e.g. a tap on a relay that
// outlives the reload would show the old alert text.

#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach-o/nlist.h>

static NSString *const kInjectionNotification = @"INJECTION_BUNDLE_NOTIFICATION";

// MARK: - RxSwift DisposeBag reset

// Swift ABI entry points, looked up at runtime so the app needs no changes:
//   type metadata accessor for RxSwift.DisposeBag
//   RxSwift.DisposeBag.__allocating_init() -> DisposeBag   (returns +1)
typedef struct { const void *metadata; size_t state; } ARMetadataResponse;
typedef ARMetadataResponse (*ARMetadataAccessor)(size_t request) __attribute__((swiftcall));
typedef void *(*ARAllocatingInit)(const void *metatype __attribute__((swift_context))) __attribute__((swiftcall));

static id ARMakeDisposeBag(void) {
    static ARMetadataAccessor accessor;
    static ARAllocatingInit allocInit;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        accessor = (ARMetadataAccessor)dlsym(RTLD_DEFAULT, "$s7RxSwift10DisposeBagCMa");
        allocInit = (ARAllocatingInit)dlsym(RTLD_DEFAULT, "$s7RxSwift10DisposeBagCACycfC");
    });
    if (!accessor || !allocInit) return nil;
    const void *metadata = accessor(0).metadata;
    return metadata ? (__bridge_transfer id)allocInit(metadata) : nil;
}

/// Swaps the `disposeBag` stored property (declared on BaseViewController) for a
/// fresh DisposeBag. Returns NO if there is no such property or RxSwift isn't loaded.
static BOOL ARResetDisposeBag(UIViewController *vc) {
    Ivar ivar = class_getInstanceVariable(object_getClass(vc), "disposeBag");
    if (!ivar) return NO;
    id fresh = ARMakeDisposeBag();
    if (!fresh) return NO;
    void **slot = (void **)((uint8_t *)(__bridge void *)vc + ivar_getOffset(ivar));
    void *old = *slot;
    *slot = (__bridge_retained void *)fresh;
    if (old) {
        (void)(__bridge_transfer id)old;   // release → DisposeBag deinit disposes old bindings
    }
    return YES;
}

// MARK: - Fresh view properties

/// Calls block with every defined symbol (name with its leading "_", address) of
/// loaded image `index`. Images in the shared cache (system libraries) are skipped.
static void AREachSymbol(uint32_t index, void (^block)(const char *name, void *address)) {
    const struct mach_header_64 *header = (const struct mach_header_64 *)_dyld_get_image_header(index);
    if (!header || header->magic != MH_MAGIC_64 || (header->flags & MH_DYLIB_IN_CACHE)) return;
    intptr_t slide = _dyld_get_image_vmaddr_slide(index);
    const struct symtab_command *symtab = NULL;
    const struct segment_command_64 *linkedit = NULL;
    const struct load_command *command = (const struct load_command *)(header + 1);
    for (uint32_t i = 0; i < header->ncmds; i++) {
        if (command->cmd == LC_SYMTAB) {
            symtab = (const struct symtab_command *)command;
        } else if (command->cmd == LC_SEGMENT_64 &&
                   strcmp(((const struct segment_command_64 *)command)->segname, SEG_LINKEDIT) == 0) {
            linkedit = (const struct segment_command_64 *)command;
        }
        command = (const struct load_command *)((const char *)command + command->cmdsize);
    }
    if (!symtab || !linkedit) return;
    uintptr_t base = (uintptr_t)slide + linkedit->vmaddr - linkedit->fileoff;
    const struct nlist_64 *symbols = (const struct nlist_64 *)(base + symtab->symoff);
    const char *strings = (const char *)(base + symtab->stroff);
    for (uint32_t i = 0; i < symtab->nsyms; i++) {
        if ((symbols[i].n_type & N_STAB) || (symbols[i].n_type & N_TYPE) != N_SECT) continue;
        block(strings + symbols[i].n_un.n_strx, (void *)(symbols[i].n_value + slide));
    }
}

/// The property name in "variable initialization expression of M.C.(name in _HASH) : T"
/// or "variable initialization expression of M.C.name : T".
static NSString *ARPropertyName(const char *symbol, Class cls) {
    typedef char *(*ARDemangle)(const char *, size_t, char *, size_t *, uint32_t);
    static ARDemangle demangle;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ demangle = (ARDemangle)dlsym(RTLD_DEFAULT, "swift_demangle"); });
    if (!demangle) return nil;
    const char *mangled = symbol + 1;   // without the leading "_"
    char *text = demangle(mangled, strlen(mangled), NULL, NULL, 0);
    if (!text) return nil;
    NSString *demangled = @(text);
    free(text);
    NSString *marker = [NSString stringWithFormat:@"variable initialization expression of %@.",
                        NSStringFromClass(cls)];
    if (![demangled hasPrefix:marker]) return nil;
    NSString *rest = [demangled substringFromIndex:marker.length];
    NSRange end = [rest rangeOfString:[rest hasPrefix:@"("] ? @" in " : @" : "];
    if (end.location == NSNotFound) return nil;
    return [rest substringWithRange:NSMakeRange([rest hasPrefix:@"("] ? 1 : 0,
                                                end.location - ([rest hasPrefix:@"("] ? 1 : 0))];
}

typedef void *(*ARPropertyInitializer)(void) __attribute__((swiftcall));

/// Gives every stored property of `vc` (its class and superclasses) whose value
/// is a view and that has an initial value a new instance, made by the newest
/// loaded code for that expression (the injected image, else the original).
/// Returns the number of views replaced.
static NSUInteger ARRefreshViewProperties(UIViewController *vc) {
    NSUInteger replaced = 0;
    for (Class cls = object_getClass(vc); cls && cls != UIViewController.class; cls = class_getSuperclass(cls)) {
        // property name -> initializer, from the newest image that has any for this class.
        // Mangled names shorten repeated words (LoginViewController in module LoginKit
        // is "0A14ViewController"), so the names are compared demangled.
        NSMutableDictionary<NSString *, NSValue *> *initializers = [NSMutableDictionary new];
        for (uint32_t index = _dyld_image_count(); index-- > 0 && initializers.count == 0;) {
            AREachSymbol(index, ^(const char *name, void *address) {
                size_t length = strlen(name);
                if (length < 9 || strncmp(name, "_$s", 3) != 0) return;
                // only class-typed values (…C, or Optional …CSg): a single object pointer
                if (strcmp(name + length - 5, "Cvpfi") != 0 && strcmp(name + length - 7, "CSgvpfi") != 0) return;
                NSString *property = ARPropertyName(name, cls);
                if (property) initializers[property] = [NSValue valueWithPointer:address];
            });
        }

        for (NSString *property in initializers) {
            Ivar ivar = NULL;
            unsigned int count = 0;
            Ivar *ivars = class_copyIvarList(cls, &count);
            for (unsigned int i = 0; i < count; i++) {
                if (strcmp(ivar_getName(ivars[i]), property.UTF8String) == 0) { ivar = ivars[i]; break; }
            }
            free(ivars);
            if (!ivar) continue;
            void **slot = (void **)((uint8_t *)(__bridge void *)vc + ivar_getOffset(ivar));
            id old = (__bridge id)*slot;
            if (!old || ![old isKindOfClass:UIView.class]) continue;   // only views, and not nil
            ARPropertyInitializer make = (ARPropertyInitializer)initializers[property].pointerValue;
            void *fresh = make();
            if (!fresh) continue;
            [(UIView *)old removeFromSuperview];
            *slot = fresh;   // +1 from the initializer
            (void)(__bridge_transfer id)(__bridge void *)old;   // release the old view
            replaced++;
        }
    }
    return replaced;
}

// MARK: - Screen reload

static UIViewController *ARVisibleController(UIViewController *vc) {
    while (vc) {
        UIViewController *presented = vc.presentedViewController;
        if (presented && !presented.isBeingDismissed &&
            ![presented isKindOfClass:UIAlertController.class]) {
            vc = presented;
        } else if ([vc isKindOfClass:UINavigationController.class] &&
                   ((UINavigationController *)vc).topViewController) {
            vc = ((UINavigationController *)vc).topViewController;
        } else if ([vc isKindOfClass:UITabBarController.class] &&
                   ((UITabBarController *)vc).selectedViewController) {
            vc = ((UITabBarController *)vc).selectedViewController;
        } else {
            return vc;
        }
    }
    return nil;
}

static UIWindow *ARKeyWindow(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.isKeyWindow) return window;
        }
    }
    return nil;
}

/// SwiftUI screens (UIHostingController and subclasses) can't be rebuilt the
/// UIKit way: removing the hosting view's subviews would blank the screen.
static BOOL ARIsSwiftUIHost(UIViewController *vc) {
    for (Class cls = object_getClass(vc); cls; cls = class_getSuperclass(cls)) {
        if ([NSStringFromClass(cls) containsString:@"UIHostingController"]) return YES;
    }
    return NO;
}

static void ARReload(UIViewController *vc) {
    if (!vc.isViewLoaded) return;
    if (ARIsSwiftUIHost(vc)) {
        printf("🔥 AutoReload: %s is a SwiftUI screen; it isn't rebuilt automatically. "
               "Press r to restart, or use the Inject package's @ObserveInjection.\n",
               NSStringFromClass(vc.class).UTF8String);
        return;
    }
    BOOL resetBindings = ARResetDisposeBag(vc);
    UIView *view = vc.view;
    // A UITableViewController's or UICollectionViewController's view is the list
    // itself: its subviews are the cells, which the list keeps track of. Removing
    // them blanks the screen, and viewDidLoad doesn't bring them back (D35). The
    // list is reloaded instead, so changed cell code shows too.
    BOOL listRoot = [view isKindOfClass:UITableView.class] || [view isKindOfClass:UICollectionView.class];
    if (!listRoot) {
        for (UIView *subview in [view.subviews copy]) {
            [subview removeFromSuperview];
        }
        for (CALayer *layer in [view.layer.sublayers copy]) {
            [layer removeFromSuperlayer];
        }
    }
    NSUInteger fresh = ARRefreshViewProperties(vc);
    [vc viewDidLoad];
    if (listRoot) [(id)view reloadData];
    [vc viewWillAppear:NO];
    [view setNeedsLayout];
    [view layoutIfNeeded];
    [vc viewDidAppear:NO];

    // Brief flash so you can see the reload happen.
    UIView *flash = [[UIView alloc] initWithFrame:view.bounds];
    flash.backgroundColor = [UIColor.systemYellowColor colorWithAlphaComponent:0.25];
    flash.userInteractionEnabled = NO;
    [view addSubview:flash];
    [UIView animateWithDuration:0.4 animations:^{ flash.alpha = 0; }
                     completion:^(BOOL done) { [flash removeFromSuperview]; }];
    printf("🔥 AutoReload: reloaded %s (%lu view propert%s recreated%s)\n", NSStringFromClass(vc.class).UTF8String,
           (unsigned long)fresh, fresh == 1 ? "y" : "ies", resetBindings ? ", old Rx bindings disposed" : "");
}

__attribute__((constructor))
static void ARInstall(void) {
    [NSNotificationCenter.defaultCenter
        addObserverForName:kInjectionNotification
                    object:nil
                     queue:NSOperationQueue.mainQueue
                usingBlock:^(NSNotification *note) {
        UIViewController *top = ARVisibleController(ARKeyWindow().rootViewController);
        if (top) ARReload(top);
    }];
    // HOTRELOAD_OPEN_URL (OPEN_URL, D42): opened from inside the app once it is
    // first active, as if a link was tapped. From inside, iOS doesn't ask
    // "Open in <app>?" (it does for `simctl openurl`), and an https link is only
    // taken as a universal link, never handed to Safari.
    const char *openURL = getenv("HOTRELOAD_OPEN_URL");
    if (openURL && *openURL) {
        NSString *text = @(openURL);
        __block id activeObserver = [NSNotificationCenter.defaultCenter
            addObserverForName:UIApplicationDidBecomeActiveNotification
                        object:nil
                         queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *note) {
            [NSNotificationCenter.defaultCenter removeObserver:activeObserver];
            activeObserver = nil;
            NSURL *url = [NSURL URLWithString:text];
            if (!url) {
                printf("🔥 AutoReload: couldn't open %s: not a valid URL\n", openURL);
                return;
            }
            BOOL web = [url.scheme.lowercaseString hasPrefix:@"http"];
            NSDictionary *options = web ? @{UIApplicationOpenURLOptionUniversalLinksOnly: @YES} : @{};
            [UIApplication.sharedApplication openURL:url options:options completionHandler:^(BOOL success) {
                if (success) {
                    printf("🔥 AutoReload: opened %s\n", openURL);
                } else {
                    printf("🔥 AutoReload: couldn't open %s: %s\n", openURL, web
                           ? "it isn't a universal link of an installed app"
                           : "no app handles its scheme (add it to CFBundleURLTypes in Info.plist)");
                }
            }];
        }];
    }
    printf("🔥 AutoReload helper loaded: the visible screen reloads after each injection.\n");
}
