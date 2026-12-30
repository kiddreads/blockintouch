// Share worlds: a three-finger double tap lists your worlds and shares one as a .mcworld. AGPL-3.0.
// A tweak can't make the game's folder appear in Files (that is the host's Info.plist), so this
// exports a copy through the share sheet (AirDrop, Save to Files, …). Worlds are only read.
#import "BTCommon.h"
#import "BTZip.h"

#define ShareTarget BT_CLASS(BTTShareTarget)

@interface ShareTarget : NSObject <UIGestureRecognizerDelegate>
@end

static BOOL busy;

static NSString *exportFolder(void) {
    return [NSTemporaryDirectory() stringByAppendingPathComponent:@"BedrockShareWorlds"];
}

static UIViewController *topController(UIWindow *window) {
    UIViewController *top = window.rootViewController;
    while (top.presentedViewController) top = top.presentedViewController;
    return top;
}

static void showMessage(UIWindow *window, NSString *title, NSString *message) {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
    [topController(window) presentViewController:alert animated:YES completion:nil];
}

/// World folders (those with a level.dat), newest first.
static NSArray<NSURL *> *worlds(void) {
    NSFileManager *files = NSFileManager.defaultManager;
    NSString *home = NSHomeDirectory();
    NSMutableArray<NSURL *> *found = [NSMutableArray array];
    for (NSString *base in @[@"Documents/games/com.mojang/minecraftWorlds",
                             @"Library/Application Support/games/com.mojang/minecraftWorlds"]) {
        NSURL *folder = [NSURL fileURLWithPath:[home stringByAppendingPathComponent:base] isDirectory:YES];
        for (NSURL *world in [files contentsOfDirectoryAtURL:folder includingPropertiesForKeys:@[NSURLContentModificationDateKey]
                                                    options:NSDirectoryEnumerationSkipsHiddenFiles error:nil]) {
            if ([files fileExistsAtPath:[world.path stringByAppendingPathComponent:@"level.dat"]]) [found addObject:world];
        }
    }
    [found sortUsingComparator:^NSComparisonResult(NSURL *a, NSURL *b) {
        NSDate *first = nil, *second = nil;
        [a getResourceValue:&first forKey:NSURLContentModificationDateKey error:nil];
        [b getResourceValue:&second forKey:NSURLContentModificationDateKey error:nil];
        return [second ?: NSDate.distantPast compare:first ?: NSDate.distantPast];
    }];
    return found;
}

static NSString *worldName(NSURL *world) {
    NSString *name = [NSString stringWithContentsOfURL:[world URLByAppendingPathComponent:@"levelname.txt"]
                                              encoding:NSUTF8StringEncoding error:nil];
    name = [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return name.length ? name : world.lastPathComponent;
}

static void presentShareSheet(UIWindow *window, NSURL *file) {
    UIActivityViewController *sheet = [[UIActivityViewController alloc] initWithActivityItems:@[file] applicationActivities:nil];
    sheet.completionWithItemsHandler = ^(UIActivityType type, BOOL completed, NSArray *items, NSError *error) {
        // a cancelled sheet leaves nothing behind; a finished one may still be copying, so the
        // folder is cleared at the next export or launch instead
        if (!completed && !type) [NSFileManager.defaultManager removeItemAtPath:exportFolder() error:nil];
    };
    UIViewController *top = topController(window);
    sheet.popoverPresentationController.sourceView = top.view; // required on iPad
    sheet.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(top.view.bounds), CGRectGetMidY(top.view.bounds), 1, 1);
    sheet.popoverPresentationController.permittedArrowDirections = 0;
    [top presentViewController:sheet animated:YES completion:nil];
}

static void exportWorld(UIWindow *window, NSURL *world) {
    busy = YES;
    NSString *name = worldName(world);
    NSString *safe = [[name componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/\\:*?\"<>|\n\r"]]
                      componentsJoinedByString:@"-"];
    if (safe.length > 60) safe = [safe substringToIndex:[safe rangeOfComposedCharacterSequenceAtIndex:60].location];
    if (!safe.length || [safe hasPrefix:@"."]) safe = @"World";

    UIAlertController *progress = [UIAlertController alertControllerWithTitle:@"Packing world…" message:name
                                                               preferredStyle:UIAlertControllerStyleAlert];
    [topController(window) presentViewController:progress animated:YES completion:^{
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSFileManager *files = NSFileManager.defaultManager;
            [files removeItemAtPath:exportFolder() error:nil];
            [files createDirectoryAtPath:exportFolder() withIntermediateDirectories:YES attributes:nil error:nil];
            NSString *output = [exportFolder() stringByAppendingPathComponent:[safe stringByAppendingPathExtension:@"mcworld"]];
            char message[1024] = "";
            int status = BTTZipDirectory(world.fileSystemRepresentation, output.fileSystemRepresentation, message, sizeof(message));
            NSString *failure = status ? @(message) ?: @"The world couldn't be packed." : nil;
            dispatch_async(dispatch_get_main_queue(), ^{
                [progress dismissViewControllerAnimated:YES completion:^{
                    busy = NO;
                    if (failure) {
                        BTTLog(@"Share worlds: %@", failure);
                        showMessage(window, @"Couldn’t share the world", failure);
                    } else {
                        presentShareSheet(window, [NSURL fileURLWithPath:output]);
                    }
                }];
            });
        });
    }];
}

static void showWorlds(UIWindow *window) {
    UIViewController *top = topController(window);
    if (busy || !top || [top isKindOfClass:UIAlertController.class] || [top isKindOfClass:UIActivityViewController.class]) return;
    NSArray<NSURL *> *found = worlds();
    if (!found.count) {
        showMessage(window, @"Share worlds", @"No worlds saved on this device yet.");
        return;
    }
    UIAlertController *list = [UIAlertController alertControllerWithTitle:@"Share a world"
        message:@"Save & Quit the world first, so the copy is complete." preferredStyle:UIAlertControllerStyleAlert];
    for (NSURL *world in found) {
        [list addAction:[UIAlertAction actionWithTitle:worldName(world) style:UIAlertActionStyleDefault
                                               handler:^(UIAlertAction *action) { exportWorld(window, world); }]];
    }
    [list addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [top presentViewController:list animated:YES completion:nil];
}

@implementation ShareTarget

- (void)tapped:(UITapGestureRecognizer *)tap {
    if (tap.state == UIGestureRecognizerStateRecognized) showWorlds((UIWindow *)tap.view);
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return YES;
}

@end

void BTTInstallShareWorlds(void) {
    if (!BTTBool(@"shareWorlds", YES) || !BTTClaim("shareworlds")) return;
    static ShareTarget *target;
    target = [ShareTarget new];
    [NSFileManager.defaultManager removeItemAtPath:exportFolder() error:nil];
    BTTOnWindows(^(UIWindow *window) {
        static const void *added = &added;
        if (objc_getAssociatedObject(window, added)) return;
        objc_setAssociatedObject(window, added, @YES, OBJC_ASSOCIATION_RETAIN);
        BTTLog(@"Share worlds: adding the gesture to %@", NSStringFromClass(window.class));
        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:target action:@selector(tapped:)];
        tap.numberOfTouchesRequired = 3;
        tap.numberOfTapsRequired = 2;
        tap.cancelsTouchesInView = NO;
        tap.delaysTouchesBegan = NO;
        tap.delaysTouchesEnded = NO;
        tap.delegate = target;
        [window addGestureRecognizer:tap];
    });
    BTTLog(@"Share worlds: on (three-finger double tap)");
}
