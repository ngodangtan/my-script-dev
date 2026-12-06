// AutoReload.m: development helper for InjectionNext hot reload.
//
// hotreload-ios.sh compiles this into a small simulator dylib and loads it into the
// app with DYLD_INSERT_LIBRARIES, next to InjectionNext's iOSInjection bundle.
// The app target never links or contains it.
//
// InjectionNext swaps in new code but can't know what to re-run to redraw the UI.
// After every injection this helper rebuilds the screen on top: it removes the
// view controller's subviews and runs viewDidLoad/viewWillAppear/viewDidAppear
// again. Because it reacts to every injection, saving any file (a view
// controller, a view model, a cell, ...) refreshes the visible screen.
//
// Before re-binding, it replaces the view controller's RxSwift `disposeBag` with
// a new one. Releasing the old bag disposes the old subscriptions. Otherwise they
// would stay alive and keep running the old code, e.g. a tap on a relay that
// outlives the reload would show the old alert text.

#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <objc/runtime.h>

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
    for (UIView *subview in [view.subviews copy]) {
        [subview removeFromSuperview];
    }
    for (CALayer *layer in [view.layer.sublayers copy]) {
        [layer removeFromSuperlayer];
    }
    [vc viewDidLoad];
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
    printf("🔥 AutoReload: reloaded %s%s\n", NSStringFromClass(vc.class).UTF8String,
           resetBindings ? " (old Rx bindings disposed)" : "");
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
    printf("🔥 AutoReload helper loaded: the visible screen reloads after each injection.\n");
}
