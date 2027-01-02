// Blockintouch's touch controls on an Amethyst or Crystall game screen (BITTouch.m).

#import <UIKit/UIKit.h>

// Call at the start of SurfaceViewController's loadCustomControls. YES when the touch file named by
// BLOCKINTOUCH_TOUCH replaced the engine's own layout, which then stays unloaded.
BOOL BITTouchTakesOver(UIViewController *game);

// A Block button beside Attack (for a sword held in 1.8.9 and older), shown or hidden. It holds the
// game's Use key. NO when these controls aren't on screen: then show a button of your own.
BOOL BITTouchShowBlock(BOOL show);
