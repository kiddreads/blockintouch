// What BITTouch.m takes from the engines' utils.h and environ.h, for the Mac check.
#import <UIKit/UIKit.h>
#define ACTION_MOVE_MOTION 3
extern int isGrabbing;
int callback_SurfaceViewController_touchHotbar(CGFloat x, CGFloat y);
void CallbackBridge_nativeSendCursorPos(char event, CGFloat x, CGFloat y);
void CallbackBridge_nativeSendKey(int key, int scancode, int action, int mods);
void CallbackBridge_nativeSendMouseButton(int button, int action, int mods);
void CallbackBridge_nativeSendScroll(CGFloat xoffset, CGFloat yoffset);
