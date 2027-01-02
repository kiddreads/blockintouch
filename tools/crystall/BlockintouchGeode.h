// Put in front of every Objective-C file of Crystall by CMake (patches/0001-embed-as-a-dylib.patch).
//
// Crystall is an app and reads its files from the main bundle. Here it lives in a folder of
// Blockintouch.app (Geode/), so `mainBundle` means that folder, and `imageNamed:` looks in its
// Assets.car. What has to be the real app (its bundle id for StikDebug's links, the Java runtimes
// it shares with Blockintouch's other Java engine) says so.
#pragma once
#ifdef __OBJC__
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

/// Blockintouch.app itself.
NSString *BITAppPath(void);

@interface NSBundle (BITGeode)
/// Blockintouch.app/Geode.
+ (NSBundle *)bit_geodeBundle;
/// The app's id for the Geode folder, any other bundle's own.
- (NSString *)bit_bundleIdentifier;
@end

@interface UIImage (BITGeode)
+ (UIImage *)bit_imageNamed:(NSString *)name;
@end

/// Takes a message Blockintouch shows itself. NO: Crystall shows it.
BOOL BITGeodeTookDialog(NSString *title, NSString *message);
/// The game or an installer didn't start and its screen goes away. YES: nothing left to do.
BOOL BITGeodeReturned(UIWindow *window);
void showDialog(NSString *title, NSString *message); // ios_uikit_bridge.m

#define mainBundle bit_geodeBundle
#define bundleIdentifier bit_bundleIdentifier
#define imageNamed bit_imageNamed
#endif
