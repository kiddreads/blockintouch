// What BITTouch.m takes from the engines' SurfaceViewController.h, for the Mac check.
#import <UIKit/UIKit.h>
@interface ControlLayout : UIView
- (void)removeAllButtons;
@end
@interface SurfaceViewController : UIViewController
@property(nonatomic) ControlLayout *ctrlView;
@property(nonatomic) UIView *surfaceView;
@property(nonatomic) UIView *rootView;
@property(nonatomic) UIScreenEdgePanGestureRecognizer *edgeGesture;
@end
