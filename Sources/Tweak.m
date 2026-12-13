// AllowNotification (自动允许通知) — 两个功能：
//
// 1. 自动按掉 iOS 首次运行的权限弹窗（从 SpringBoard 里，像手动点了一下）：
//      通知     “App”想给你发送通知                  → 允许
//      定位     允许“App”使用你的位置？              → 使用 App 时允许
//      照片     允许“App”访问你的照片？              → 允许完全访问
//      本地网络 / 相机 / 麦克风                        → 允许 / 好
//      无线数据 “允许“App”使用无线数据？”            → 无线局域网与蜂窝网络
//      跟踪     允许“App”跟踪…活动吗？              → 要求 App 不跟踪
//
// 2. 把所有 App 的通知横幅风格从“持续”改成“临时”，SpringBoard 每次启动跑
//    一遍，新装的 App 也会被纠正。
//
// 各自的原理：
// - 弹窗：UserNotifications 的 UNSAuthorizationAlertController（含三个子类）
//   通过 -presentAuthorizationAlertForBundleIdentifier:… 把弹窗交上来，弹窗
//   本体是 _SBAlertController（UIAlertController 子类），viewDidAppear 之后用
//   -_dismissAnimated:triggeringAction: 按下目标按钮，走系统自己的处理链。
//   通知弹窗带 bundle id，其余弹窗按标题关键词识别（中英文都认）。
//   跟踪弹窗走 PDCPrivacyAlertPresenter：直接答 2（不跟踪），弹窗不出现；
//   App 内的 ATT 请求（filter 的 Classes: UIApplication 注入进 App）同理。
// - 横幅：/var/mobile/Library/BulletinBoard/VersionedSectionInfo.plist，每个
//   App 一条 NSKeyedArchiver 归档的 BBSectionInfo，其 sectionInfoSettings
//   （BBSectionInfoSettings）的 alertType 是 1=临时、2=持续；设置 App 的
//   “横幅风格”一栏读写的就是它。改完杀掉 usernotificationsd 让它重读。
//
// 系统自带 App（com.apple.*）的弹窗一律不碰：它们的授权走另一条 XPC 链，
// 代按会让请求方进程被 XPC fault 杀掉，设备进安全模式（1.0.x 的教训）。
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <os/log.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <sys/sysctl.h>
#import <signal.h>
#import <string.h>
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

// Built-in apps are Apple's own, and every one of their bundle ids begins with
// com.apple. Answering a prompt their request put up faults the requesting
// process with an XPC fault and drops the device into safe mode, so this tweak
// never touches those prompts.
static BOOL IsSystemBundleID(NSString *bundleID) {
    return bundleID != nil && [bundleID hasPrefix:@"com.apple."];
}

// The app whose permission request put the alert on screen is the frontmost
// app. Several private spellings have existed across iOS versions.
static NSString *FrontmostBundleID(void);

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
    if (bundle != nil && !IsSystemBundleID(bundle)) gPendingNotificationBundleID = [bundle copy];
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

// Press the button once the alert has settled on screen. Answering inside
// viewDidAppear: pulls the alert out from under the permission request that put
// it there: the request's XPC reply is lost, the *asking app* is killed with an
// XPC fault and the device drops into safe mode. A short delay lets the alert
// finish presenting first, and the press then goes through the system's own
// action handler exactly like a tap.
static void DismissWith(UIAlertController *alert, id action) {
    if (alert == nil || action == nil) return;
    if (![alert respondsToSelector:@selector(_dismissAnimated:triggeringAction:)]) {
        os_log_error(TweakLog(), "alert cannot be dismissed by action");
        return;
    }
    UIAlertController *keptAlert = alert;
    id keptAction = action;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        @try {
            ((DismissWithActionFn)objc_msgSend)(keptAlert, @selector(_dismissAnimated:triggeringAction:),
                                                YES, keptAction);
        } @catch (NSException *exception) {
            os_log_error(TweakLog(), "dismiss failed: %{public}s", exception.reason.UTF8String ?: "?");
        }
    });
}

static void HookedViewDidAppear(id self, SEL _cmd, BOOL animated) {
    if (gOriginalViewDidAppear != NULL) gOriginalViewDidAppear(self, _cmd, animated);
    @try {
        if (![self isKindOfClass:[UIAlertController class]]) return;
        UIAlertController *alert = (UIAlertController *)self;
        const char *title = alert.title.UTF8String ?: "";

        // The app whose request put this alert up. Notification alerts carry the
        // bundle id we recorded; SpringBoard's other prompts belong to the
        // frontmost app. We cannot attribute the others, so we leave them alone
        // rather than risk answering a system app's prompt.
        NSString *requester = nil;
        if (IsWirelessDataPrompt(alert) || TitleNamesPermission(alert.title)) {
            requester = FrontmostBundleID();
        } else {
            requester = gPendingNotificationBundleID;
        }
        if (requester == nil) {
            os_log(TweakLog(), "alert “%{public}s”: no requester, leaving it alone", title);
            return;
        }
        if (IsSystemBundleID(requester)) {
            os_log(TweakLog(), "skip system-app prompt for %{public}s (title “%{public}s”)",
                   requester.UTF8String, title);
            return;
        }

        if (IsWirelessDataPrompt(alert)) {
            id action = [alert actions].firstObject;
            os_log(TweakLog(), "wireless data prompt “%{public}s”: pressing %{public}s",
                   title,
                   action != nil ? [[(UIAlertAction *)action title] UTF8String] : "(none)");
            DismissWith(alert, action);
            return;
        }

        if (TitleNamesPermission(alert.title)) {
            id action = GrantActionOf(alert);
            os_log(TweakLog(), "permission prompt “%{public}s”: pressing %{public}s",
                   title,
                   action != nil ? [[(UIAlertAction *)action title] UTF8String] : "(none)");
            DismissWith(alert, action);
            return;
        }

        id action = AllowActionOf(alert);
        os_log(TweakLog(), "notification alert for %{public}s: pressing %{public}s",
               gPendingNotificationBundleID.UTF8String,
               action != nil ? [[(UIAlertAction *)action title] UTF8String] : "(none)");
        if (action == nil) return;
        gPendingNotificationBundleID = nil;
        DismissWith(alert, action);
    } @catch (NSException *exception) {
        os_log_error(TweakLog(), "alert handling failed: %{public}s", exception.reason.UTF8String ?: "?");
    }
}

// The app whose permission request put the alert on screen is the frontmost
// app. Several private spellings have existed across iOS versions.
static NSString *FrontmostBundleID(void) {
    UIApplication *application = [UIApplication sharedApplication];
    if (application != nil) {
        SEL selectors[] = {
            @selector(_accessibilityFrontMostApplication),
            @selector(frontmostApplication),
        };
        for (size_t i = 0; i < sizeof(selectors) / sizeof(selectors[0]); i++) {
            if (![application respondsToSelector:selectors[i]]) continue;
            id front = ((id (*)(id, SEL))objc_msgSend)(application, selectors[i]);
            if (front == nil) continue;
            if ([front respondsToSelector:@selector(bundleIdentifier)]) {
                NSString *bundleID = ((id (*)(id, SEL))objc_msgSend)(front, @selector(bundleIdentifier));
                if (bundleID.length > 0) return bundleID;
            }
        }
    }
    Class controllerClass = NSClassFromString(@"SBApplicationController");
    if (controllerClass != Nil && [controllerClass respondsToSelector:@selector(sharedInstance)]) {
        id controller = ((id (*)(id, SEL))objc_msgSend)(controllerClass, @selector(sharedInstance));
        if (controller != nil && [controller respondsToSelector:@selector(frontmostApplication)]) {
            id front = ((id (*)(id, SEL))objc_msgSend)(controller, @selector(frontmostApplication));
            if (front != nil && [front respondsToSelector:@selector(bundleIdentifier)]) {
                NSString *bundleID = ((id (*)(id, SEL))objc_msgSend)(front, @selector(bundleIdentifier));
                if (bundleID.length > 0) return bundleID;
            }
        }
    }
    return nil;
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
        // Two arguments on purpose: the block takes the status, and a block that
        // also expects an error object gets nil rather than a stale register.
        ((void (^)(long, id))handler)(2, nil);
        return;
    }
    if (gOriginalRequestTracking != NULL) gOriginalRequestTracking(self, _cmd, handler);
}

#pragma mark - banner style

// usernotificationsd keeps the settings in memory; after changing the file, kill
// it and launchd starts it again with the new values. It runs as mobile, like
// SpringBoard, so no root is needed.
static void RestartUserNotificationsDaemon(void) {
    int mib[4] = {CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0};
    size_t size = 0;
    if (sysctl(mib, 4, NULL, &size, NULL, 0) != 0 || size == 0) return;
    for (int attempt = 0; attempt < 2; attempt++) {
        size_t len = size * (attempt == 0 ? 2 : 1);
        struct kinfo_proc *procs = malloc(len);
        if (procs == NULL) return;
        if (sysctl(mib, 4, procs, &len, NULL, 0) == 0) {
            size_t count = len / sizeof(struct kinfo_proc);
            for (size_t i = 0; i < count; i++) {
                if (strncmp(procs[i].kp_proc.p_comm, "usernotification", 16) == 0) {
                    pid_t pid = procs[i].kp_proc.p_pid;
                    kill(pid, SIGKILL);
                    os_log(TweakLog(), "restarted usernotificationsd (pid %d)", pid);
                    free(procs);
                    return;
                }
            }
        }
        free(procs);
    }
}

// Set every app's alertType to 1 (临时) in VersionedSectionInfo.plist; returns
// how many sections changed, or -1 on a hard error.
static int FixBannerStylesOnce(void) {
    NSString *path = @"/var/mobile/Library/BulletinBoard/VersionedSectionInfo.plist";
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (data == nil) {
        os_log_error(TweakLog(), "cannot read %{public}s", path.UTF8String);
        return -1;
    }

    NSPropertyListFormat format = NSPropertyListBinaryFormat_v1_0;
    NSError *error = nil;
    id top = [NSPropertyListSerialization propertyListWithData:data
                                                       options:NSPropertyListMutableContainers
                                                        format:&format
                                                         error:&error];
    if (![top isKindOfClass:[NSDictionary class]]) {
        os_log_error(TweakLog(), "unexpected plist root: %{public}s",
                     error.localizedDescription.UTF8String ?: "?");
        return -1;
    }
    NSMutableDictionary *sectionInfo = top[@"sectionInfo"];
    if (![sectionInfo isKindOfClass:[NSMutableDictionary class]]) {
        os_log_error(TweakLog(), "no sectionInfo dictionary");
        return -1;
    }

    // The blobs archive BBSectionInfo objects; load BulletinBoard first. The
    // framework binary sits in the dyld shared cache, so dlopen hits it.
    if (objc_getClass("BBSectionInfo") == Nil) {
        dlopen("/System/Library/PrivateFrameworks/BulletinBoard.framework/BulletinBoard", RTLD_LAZY);
    }
    if (objc_getClass("BBSectionInfo") == Nil) {
        os_log_error(TweakLog(), "BBSectionInfo not available");
        return -1;
    }

    int changed = 0;
    for (NSString *bundleID in [sectionInfo allKeys]) {
        NSData *blob = sectionInfo[bundleID];
        if (![blob isKindOfClass:[NSData class]]) continue;
        id section = [NSKeyedUnarchiver unarchiveObjectWithData:blob];
        if (section == nil) continue;
        id settings = [section valueForKey:@"sectionInfoSettings"];
        if (settings == nil) continue;
        id alertType = [settings valueForKey:@"alertType"];
        if (![alertType respondsToSelector:@selector(intValue)]) continue;
        if ([alertType intValue] == 1) continue;

        [settings setValue:@1 forKey:@"alertType"];
        NSData *newBlob = [NSKeyedArchiver archivedDataWithRootObject:section
                                              requiringSecureCoding:NO
                                                              error:&error];
        if (newBlob == nil) {
            os_log_error(TweakLog(), "rearchive failed for %{public}s: %{public}s",
                         bundleID.UTF8String, error.localizedDescription.UTF8String ?: "?");
            continue;
        }
        sectionInfo[bundleID] = newBlob;
        os_log(TweakLog(), "banner style 2->1: %{public}s", bundleID.UTF8String);
        changed++;
    }

    if (changed == 0) return 0;

    NSData *out = [NSPropertyListSerialization dataWithPropertyList:top
                                                             format:format
                                                            options:0
                                                              error:&error];
    if (out == nil || ![out writeToFile:path atomically:YES]) {
        os_log_error(TweakLog(), "write back failed: %{public}s",
                     error.localizedDescription.UTF8String ?: "?");
        return -1;
    }
    return changed;
}

#pragma mark - install

__attribute__((constructor)) static void TweakInitialize(void) {
    // Apelin's confirm_loaded looks for this exact marker and build id under
    // the package id's subsystem. Keep the line, and keep it public.
    os_log(TweakLog(), "ApelinLoaded %{public}s in %{public}s", APELIN_BUILD_ID, getprogname());

    // --- 权限弹窗 ---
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

    // --- 横幅风格：BulletinBoard 在 SpringBoard 启动早期读这份文件，构造函数里
    // 先改一次大多赶在它读之前；10 秒后补一遍，兜住它已读过、之后又把旧值写
    // 回去的情况（那样下次注销/开机生效）。
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        int changed = FixBannerStylesOnce();
        if (changed > 0) {
            os_log(TweakLog(), "banner fix changed %d sections", changed);
            RestartUserNotificationsDaemon();
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10 * NSEC_PER_SEC)),
                       dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            int again = FixBannerStylesOnce();
            if (again > 0) {
                os_log(TweakLog(), "banner fix rerun changed %d sections", again);
                RestartUserNotificationsDaemon();
            }
        });
    });
}
