// A throwaway app that asks for notification permission once and records the
// answer, so the tweak can be checked on a device.
#import <UIKit/UIKit.h>
#import <UserNotifications/UserNotifications.h>
#import <AppTrackingTransparency/AppTrackingTransparency.h>
#import <CoreLocation/CoreLocation.h>
#import <AVFoundation/AVFoundation.h>
#import <os/log.h>

static os_log_t TLog(void) {
    static os_log_t log;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        log = os_log_create("com.mingzi88066.anntest", "test");
    });
    return log;
}

static void ANRecord(NSString *line) {
    NSLog(@"ANRecord %@", line);
    os_log(TLog(), "%{public}s", line.UTF8String);
    NSString *documents = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    if (documents.length == 0) return;
    NSString *path = [documents stringByAppendingPathComponent:@"result.txt"];
    NSString *entry = [NSString stringWithFormat:@"%@ %@\n", [NSDate date], line];
    NSString *old = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL] ?: @"";
    [[old stringByAppendingString:entry] writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}

static void ANRequest(void) {
    static BOOL asked;
    if (asked) return;
    asked = YES;
    UNUserNotificationCenter *center = [UNUserNotificationCenter currentNotificationCenter];
    [center getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *settings) {
        ANRecord([NSString stringWithFormat:@"before status=%ld", (long)settings.authorizationStatus]);
    }];
    ANRecord(@"asking");
    [center requestAuthorizationWithOptions:(UNAuthorizationOptionAlert | UNAuthorizationOptionSound |
                                            UNAuthorizationOptionBadge)
                          completionHandler:^(BOOL granted, NSError *error) {
        ANRecord([NSString stringWithFormat:@"granted=%d err=%@", granted,
                                            error.localizedDescription ?: @"-"]);
        [center getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *settings) {
            ANRecord([NSString stringWithFormat:@"after status=%ld", (long)settings.authorizationStatus]);
        }];
    }];
}

static void ANShowWindow(UIWindowScene *scene) {
    UIWindow *window = [[UIWindow alloc] initWithWindowScene:scene];
    UIViewController *root = [[UIViewController alloc] init];
    root.view.backgroundColor = [UIColor systemBackgroundColor];
    UILabel *label = [[UILabel alloc] initWithFrame:CGRectMake(20, 120, 320, 160)];
    label.numberOfLines = 0;
    label.text = @"ANTest\nnotification permission test";
    [root.view addSubview:label];
    window.rootViewController = root;
    [window makeKeyAndVisible];
    (void)window;
}

static void ANAskTracking(void);

static void ANAskCamera(void);
static void ANAskCamera(void) {
    static BOOL asked;
    if (asked) return;
    asked = YES;
    AVAuthorizationStatus status = [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo];
    ANRecord([NSString stringWithFormat:@"camera before=%ld", (long)status]);
    if (status == AVAuthorizationStatusNotDetermined) {
        ANRecord(@"asking camera");
        [AVCaptureDevice requestAccessForMediaType:AVMediaTypeVideo
                                 completionHandler:^(BOOL granted) {
            ANRecord([NSString stringWithFormat:@"camera granted=%d", granted]);
        }];
    }
}

static CLLocationManager *gLocationManager;
static void ANAskLocation(void) {
    static BOOL asked;
    if (asked) return;
    asked = YES;
    ANRecord(@"asking location");
    dispatch_async(dispatch_get_main_queue(), ^{
        gLocationManager = [[CLLocationManager alloc] init];
        [gLocationManager requestWhenInUseAuthorization];
        ANRecord([NSString stringWithFormat:@"location status=%d",
                                            (int)[CLLocationManager authorizationStatus]]);
    });
}

@interface ANSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property (nonatomic, strong) UIWindow *window;
@end

@implementation ANSceneDelegate

- (void)scene:(UIScene *)scene
    willConnectToSession:(UISceneSession *)session
                 options:(UISceneConnectionOptions *)connectionOptions {
    ANRecord(@"scene willConnect");
    if ([scene isKindOfClass:[UIWindowScene class]]) {
        ANShowWindow((UIWindowScene *)scene);
    }
    ANRequest();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        ANAskTracking();
    });
}

- (void)sceneDidBecomeActive:(UIScene *)scene {
    ANRecord(@"scene active");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        ANAskTracking();
        ANAskLocation();
        ANAskCamera();
    });
}

@end

static void ANAskTracking(void) {
    static BOOL asked;
    if (asked) return;
    asked = YES;
    ANRecord(@"asking tracking");
    [ATTrackingManager requestTrackingAuthorizationWithCompletionHandler:^(ATTrackingManagerAuthorizationStatus status) {
        ANRecord([NSString stringWithFormat:@"tracking status=%ld", (long)status]);
    }];
}

@interface ANAppDelegate : UIResponder <UIApplicationDelegate>
@end

@implementation ANAppDelegate

- (BOOL)application:(UIApplication *)application
    didFinishLaunchingWithOptions:(NSDictionary<UIApplicationLaunchOptionsKey, id> *)launchOptions {
    ANRecord(@"didFinishLaunching");
    ANRequest();
    ANAskTracking();
    return YES;
}

@end

int main(int argc, char *argv[]) {
    @autoreleasepool {
        ANRecord(@"main entered");
        ANRequest();
        [NSTimer scheduledTimerWithTimeInterval:5.0 repeats:YES block:^(NSTimer *timer) {
            UNUserNotificationCenter *center = [UNUserNotificationCenter currentNotificationCenter];
            [center getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *settings) {
                ANRecord([NSString stringWithFormat:@"tick status=%ld location=%d tracking=%ld camera=%ld",
                                                    (long)settings.authorizationStatus,
                                                    (int)[CLLocationManager authorizationStatus],
                                                    (long)[ATTrackingManager trackingAuthorizationStatus],
                                                    (long)[AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo]]);
                if ([CLLocationManager authorizationStatus] == kCLAuthorizationStatusNotDetermined) {
                    if (gLocationManager == nil) gLocationManager = [[CLLocationManager alloc] init];
                    ANRecord(@"asking location again");
                    [gLocationManager requestWhenInUseAuthorization];
                }
                if ([ATTrackingManager trackingAuthorizationStatus] == ATTrackingManagerAuthorizationStatusNotDetermined) {
                    ANRecord(@"asking tracking again");
                    [ATTrackingManager requestTrackingAuthorizationWithCompletionHandler:^(ATTrackingManagerAuthorizationStatus status) {
                        ANRecord([NSString stringWithFormat:@"tracking retry=%ld", (long)status]);
                    }];
                }
                if (settings.authorizationStatus == UNAuthorizationStatusNotDetermined) {
                    ANRecord(@"asking again");
                    [center requestAuthorizationWithOptions:(UNAuthorizationOptionAlert |
                                                            UNAuthorizationOptionSound |
                                                            UNAuthorizationOptionBadge)
                                          completionHandler:^(BOOL granted, NSError *error) {
                        ANRecord([NSString stringWithFormat:@"retry granted=%d err=%@", granted,
                                                            error.localizedDescription ?: @"-"]);
                    }];
                }
            }];
        }];
        return UIApplicationMain(argc, argv, nil, @"ANAppDelegate");
    }
}
