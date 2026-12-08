// AllowNotification (自动允许通知) — answers iOS's first-run permission prompts
// from inside SpringBoard, the way a tap would:
//
//   通知     “App”想给你发送通知                  → 允许
//   定位     允许“App”使用你的位置？              → 使用 App 时允许
//   跟踪     允许“App”跟踪你在其他公司的…活动吗？ → 要求 App 不跟踪
//
// How each one is reached:
// - notifications: UserNotifications' UNSAuthorizationAlertController (and its
//   three subclasses) put the alert up through
//   -presentAuthorizationAlertForBundleIdentifier:displayName:usageDescription:withResult:.
//   The alert itself is an _SBAlertController (a UIAlertController), so the
//   “允许” button is pressed after viewDidAppear: through
//   -_dismissAnimated:triggeringAction:, which runs the system's own handler.
// - location: SpringBoard presents a _SBAlertController with three buttons
//   (允许一次 / 使用App时允许 / 不允许); the middle one is “while using the app”.
// - tracking: SpringBoard's PDCPrivacyAlertPresenter activates a remote alert
//   and hands it a response block; answering 2 (denied) skips the alert and
//   means “要求 App 不跟踪”.
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <os/log.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import "ApelinBootstrap.h"

static os_log_t TweakLog(void) {
    static os_log_t log;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        log = os_log_create(APELIN_PACKAGE_ID, "tweak");
    });
    return log;
}

typedef void (*MSHookMessageExFn)(Class cls, SEL sel, IMP imp, IMP *result);

// Resolved at run time: the package then needs no substrate install name, and
// works whichever image the jailbreak loads it from (ElleKit's libsubstrate).
static MSHookMessageExFn ResolveHook(void) {
    static MSHookMessageExFn fn;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fn = (MSHookMessageExFn)dlsym(RTLD_DEFAULT, "MSHookMessageEx");
        if (fn != NULL) return;
        NSArray<NSString *> *candidates = @[
            @"/usr/lib/libsubstrate.dylib",
            @"/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate",
            @"/usr/lib/libellekit.dylib",
        ];
        for (NSString *path in candidates) {
            NSString *full = ApelinBootstrapPath(path);
            void *handle = full == NULL ? NULL : dlopen(full.fileSystemRepresentation, RTLD_LAZY | RTLD_GLOBAL);
            if (handle == NULL) continue;
            fn = (MSHookMessageExFn)dlsym(handle, "MSHookMessageEx");
            if (fn != NULL) return;
        }
        os_log_error(TweakLog(), "MSHookMessageEx not found");
    });
    return fn;
}

static void InstallHookOnClass(Class cls, const char *className, SEL selector, IMP hook, IMP *original) {
    MSHookMessageExFn api = ResolveHook();
    if (cls == Nil) {
        // Most of these hooks only exist in SpringBoard; a missing class in an
        // app is expected, so it is worth a note, not an error.
        os_log_info(TweakLog(), "skip %{public}s: class missing", className);
        return;
    }
    if (api == NULL) {
        os_log_error(TweakLog(), "skip %{public}s: no hook API", className);
        return;
    }
    api(cls, selector, hook, original);
    os_log(TweakLog(), "hooked %{public}s %{public}s", className, sel_getName(selector));
}

static void InstallHook(const char *className, SEL selector, IMP hook, IMP *original) {
    InstallHookOnClass(objc_getClass(className), className, selector, hook, original);
}

// A class method lives on the metaclass.
static void InstallClassMethodHook(const char *className, SEL selector, IMP hook, IMP *original) {
    Class cls = objc_getClass(className);
    InstallHookOnClass(cls == Nil ? Nil : object_getClass(cls), className, selector, hook, original);
}

static NSString *BundleIDString(id bundleID) {
    return [bundleID isKindOfClass:[NSString class]] ? (NSString *)bundleID : nil;
}

#pragma mark - notification permission

typedef void (^AnswerBlock)(long, id);
typedef void (*DismissWithActionFn)(id, SEL, BOOL, id);

static NSString *gPendingNotificationBundleID;
static IMP gOriginalPresent[4];
static void (*gOriginalViewDidAppear)(id, SEL, BOOL);

static void HandlePresent(id self, SEL _cmd, id bundleID, id displayName, id usage, id result,
                          IMP *originalSlot) {
    NSString *bundle = BundleIDString(bundleID);
    os_log(TweakLog(), "notification prompt for %{public}s (%{public}s)",
           bundle.UTF8String ?: "(nil)",
           [self class] != Nil ? class_getName([self class]) : "?");
    if (bundle != nil) gPendingNotificationBundleID = [bundle copy];
    if (originalSlot != NULL && *originalSlot != NULL) {
        ((void (*)(id, SEL, id, id, id, id))*originalSlot)(self, _cmd, bundleID, displayName, usage, result);
    }
}

static void PresentBase(id self, SEL _cmd, id b, id d, id u, id r) {
    HandlePresent(self, _cmd, b, d, u, r, &gOriginalPresent[0]);
}
static void PresentNotification(id self, SEL _cmd, id b, id d, id u, id r) {
    HandlePresent(self, _cmd, b, d, u, r, &gOriginalPresent[1]);
}
static void PresentDelivery(id self, SEL _cmd, id b, id d, id u, id r) {
    HandlePresent(self, _cmd, b, d, u, r, &gOriginalPresent[2]);
}
static void PresentCritical(id self, SEL _cmd, id b, id d, id u, id r) {
    HandlePresent(self, _cmd, b, d, u, r, &gOriginalPresent[3]);
}

// 允许 is the alert's default button (不允许 is the cancel one), so press the
// last UIAlertActionStyleDefault action.
static id AllowActionOf(UIAlertController *alert) {
    id lastDefault = nil;
    for (id action in [alert actions]) {
        if (![action isKindOfClass:[UIAlertAction class]]) continue;
        if ([(UIAlertAction *)action style] == UIAlertActionStyleDefault) lastDefault = action;
    }
    return lastDefault;
}

// The permission prompts SpringBoard puts up, and the button that grants:
//   位置  允许一次 / 使用App时允许 / 不允许          → middle
//   照片  限制访问… / 允许完全访问 / 不允许          → middle
//   相机  “App”想访问你的相机: 不允许 / 好           → last default (allow)
// The title is what tells them from an unrelated system alert, so the rules do
// not depend on the language being Chinese.
static BOOL TitleNamesPermission(NSString *title) {
    if (title.length == 0) return NO;
    static NSArray<NSString *> *keywords;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        keywords = @[
            @"想访问", @"Would Like to Access",
            @"想要查找", @"想要连接", @"Local Network", @"本地网络",
            @"你的位置", @"your location",
            @"照片", @"Photos", @"Photo Library",
        ];
    });
    for (NSString *keyword in keywords) {
        if ([title localizedCaseInsensitiveContainsString:keyword]) return YES;
    }
    return NO;
}

// “允许“App”使用无线数据？” has three buttons and the *first* grants both:
//   无线局域网与蜂窝网络 / 仅限无线局域网 / 不允许
// so it is told apart from the location and photo prompts, whose grant button is
// the middle one.
static BOOL IsWirelessDataPrompt(UIAlertController *alert) {
    NSString *title = alert.title;
    if (title.length == 0) return NO;
    if ([alert actions].count != 3) return NO;
    return [title localizedCaseInsensitiveContainsString:@"无线数据"] ||
           [title localizedCaseInsensitiveContainsString:@"Wireless Data"] ||
           [title localizedCaseInsensitiveContainsString:@"Cellular Data"];
}

static id GrantActionOf(UIAlertController *alert) {
    NSArray *actions = [alert actions];
    if (actions.count == 3) {
        // 允许完全访问 / 使用App时允许 sits in the middle, between the partial
        // and the deny button.
        id middle = actions[1];
        return [middle isKindOfClass:[UIAlertAction class]] ? middle : nil;
    }
    // Two buttons: the affirmative one is the default style (好 / 允许).
    return AllowActionOf(alert);
}

static void DismissWith(UIAlertController *alert, id action) {
    if (action == nil) return;
    ((DismissWithActionFn)objc_msgSend)(alert, @selector(_dismissAnimated:triggeringAction:), YES, action);
}

static void HookedViewDidAppear(id self, SEL _cmd, BOOL animated) {
    if (gOriginalViewDidAppear != NULL) gOriginalViewDidAppear(self, _cmd, animated);
    if (![self isKindOfClass:[UIAlertController class]]) return;
    UIAlertController *alert = (UIAlertController *)self;

    if (IsWirelessDataPrompt(alert)) {
        id action = [alert actions].firstObject;
        os_log(TweakLog(), "wireless data prompt “%{public}s”: pressing %{public}s",
               alert.title.UTF8String ?: "",
               action != nil ? [[(UIAlertAction *)action title] UTF8String] : "(none)");
        DismissWith(alert, action);
        return;
    }

    if (TitleNamesPermission(alert.title)) {
        id action = GrantActionOf(alert);
        os_log(TweakLog(), "permission prompt “%{public}s”: pressing %{public}s",
               alert.title.UTF8String ?: "",
               action != nil ? [[(UIAlertAction *)action title] UTF8String] : "(none)");
        DismissWith(alert, action);
        return;
    }

    if (gPendingNotificationBundleID == nil) return;
    id action = AllowActionOf(alert);
    os_log(TweakLog(), "notification alert for %{public}s: pressing %{public}s",
           gPendingNotificationBundleID.UTF8String,
           action != nil ? [[(UIAlertAction *)action title] UTF8String] : "(none)");
    if (action == nil) return;
    gPendingNotificationBundleID = nil;
    DismissWith(alert, action);
}

#pragma mark - app tracking transparency

// SpringBoard's own path (the privacy presenter): answer the response block
// with “denied” and never put the alert up.
static void (*gOriginalActivatePrivacyAlert)(id, SEL, id, id, id);

static void HookedActivatePrivacyAlert(id self, SEL _cmd, id identity, id settings, id handler) {
    os_log(TweakLog(), "tracking prompt (springboard) for %{public}s",
           [[identity description] UTF8String] ?: "(nil)");
    if (handler != NULL) {
        // ATTrackingManagerAuthorizationStatusDenied — “要求 App 不跟踪”.
        ((AnswerBlock)handler)(2, nil);
        os_log(TweakLog(), "tracking prompt answered: 要求 App 不跟踪");
        return;
    }
    if (gOriginalActivatePrivacyAlert != NULL) {
        gOriginalActivatePrivacyAlert(self, _cmd, identity, settings, handler);
    }
}

// The in-app path: AppTrackingTransparency asks for permission from the app's
// own process, where this dylib is loaded too (filter: UIApplication). Answering
// the handler with “denied” means the prompt never appears either.
static void (*gOriginalRequestTracking)(id, SEL, id);

static void HookedRequestTracking(id self, SEL _cmd, id handler) {
    os_log(TweakLog(), "tracking request in %{public}s: answering 要求 App 不跟踪", getprogname());
    if (handler != NULL) {
        ((void (^)(long))handler)(2);
        return;
    }
    if (gOriginalRequestTracking != NULL) gOriginalRequestTracking(self, _cmd, handler);
}

#pragma mark - install

__attribute__((constructor)) static void TweakInitialize(void) {
    // Apelin's confirm_loaded looks for this exact marker and build id under
    // the package id's subsystem. Keep the line, and keep it public.
    os_log(TweakLog(), "ApelinLoaded %{public}s in %{public}s", APELIN_BUILD_ID, getprogname());

    SEL present = @selector(presentAuthorizationAlertForBundleIdentifier:displayName:usageDescription:withResult:);
    InstallHook("UNSAuthorizationAlertController", present, (IMP)PresentBase, &gOriginalPresent[0]);
    InstallHook("UNSNotificationAuthorizationAlertController", present, (IMP)PresentNotification, &gOriginalPresent[1]);
    InstallHook("UNSNotificationDeliveryAuthorizationAlertController", present, (IMP)PresentDelivery, &gOriginalPresent[2]);
    InstallHook("UNSCriticalAlertAuthorizationAlertController", present, (IMP)PresentCritical, &gOriginalPresent[3]);
    InstallHook("UIAlertController", @selector(viewDidAppear:), (IMP)HookedViewDidAppear,
                (IMP *)&gOriginalViewDidAppear);
    InstallHook("PDCPrivacyAlertPresenter", @selector(_activateAlertHandleForIdentity:settings:repsonseHandler:),
                (IMP)HookedActivatePrivacyAlert, (IMP *)&gOriginalActivatePrivacyAlert);
    InstallClassMethodHook("ATTrackingManager", @selector(requestTrackingAuthorizationWithCompletionHandler:),
                           (IMP)HookedRequestTracking, (IMP *)&gOriginalRequestTracking);
}
