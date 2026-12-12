//
//  StreamFrameViewController.m
//  Moonlight
//
//  Created by Diego Waxemberg on 1/18/14.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "StreamFrameViewController.h"
#import "MainFrameViewController.h"
#import "VideoDecoderRenderer.h"
#import "StreamManager.h"
#import "ControllerSupport.h"
#import "DataManager.h"
#import "RelativeTouchHandler.h"
#import <UIKit/UIGestureRecognizerSubclass.h>

#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <Limelight.h>

#if TARGET_OS_TV
#import <AVFoundation/AVDisplayCriteria.h>
#import <AVKit/AVDisplayManager.h>
#import <AVKit/UIWindow.h>
#endif

@interface AVDisplayCriteria()
@property(readonly) int videoDynamicRange;
@property(readonly, nonatomic) float refreshRate;
- (id)initWithRefreshRate:(float)arg1 videoDynamicRange:(int)arg2;
@end

#if !TARGET_OS_TV
// Radial menu shown by swiping from the right edge (AnyDesk-style): keep the
// finger down, slide onto a bubble (its sub-menu opens), release to pick it.
// An item is @{@"icon": SF symbol, @"title": text, then @"action": block or @"children": items}.
static const CGFloat MLBubbleSize = 42;
static const CGFloat MLRingRadius = 90;
static const CGFloat MLSubRingRadius = 156;

@interface MLRadialMenu : UIView
- (instancetype)initWithItems:(NSArray<NSDictionary *> *)items;
- (void)showAt:(CGPoint)origin;
- (void)trackTouch:(CGPoint)p;
- (dispatch_block_t)finish; // hides the menu, returns the picked action or nil
@end

@implementation MLRadialMenu {
    NSArray<NSDictionary *> *_items;
    NSArray<UIView *> *_bubbles;
    NSMutableArray<UIView *> *_subBubbles;
    UILabel *_titleLabel;
    UISelectionFeedbackGenerator *_haptic;
    CGPoint _center;
    CGFloat _fan;        // -1: bubbles spread leftwards (right edge), 1: rightwards
    NSInteger _parent;   // item whose sub-menu is open, or highlighted leaf
    NSInteger _child;    // highlighted sub-item, or -1
    BOOL _onParent;      // finger is on the parent bubble itself
}

- (UIView *)bubbleWithSymbol:(NSString *)symbol {
    UIView *bubble = [[UIView alloc] initWithFrame:CGRectMake(0, 0, MLBubbleSize, MLBubbleSize)];
    bubble.backgroundColor = [UIColor colorWithRed:0.94 green:0.27 blue:0.27 alpha:1.0];
    bubble.layer.cornerRadius = MLBubbleSize / 2;
    bubble.layer.borderColor = [UIColor whiteColor].CGColor;
    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol]];
    icon.tintColor = [UIColor whiteColor];
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.frame = CGRectInset(bubble.bounds, 11, 11);
    [bubble addSubview:icon];
    [self addSubview:bubble];
    return bubble;
}

- (instancetype)initWithItems:(NSArray<NSDictionary *> *)items {
    self = [super initWithFrame:CGRectZero];
    self.userInteractionEnabled = NO;
    self.backgroundColor = [UIColor colorWithWhite:0 alpha:0.35];
    _items = items;
    _parent = -1;
    _child = -1;
    _haptic = [[UISelectionFeedbackGenerator alloc] init];
    _subBubbles = [NSMutableArray array];

    NSMutableArray<UIView *> *bubbles = [NSMutableArray array];
    for (NSDictionary *item in items) {
        [bubbles addObject:[self bubbleWithSymbol:item[@"icon"]]];
    }
    _bubbles = bubbles;

    _titleLabel = [[UILabel alloc] init];
    _titleLabel.backgroundColor = [UIColor colorWithRed:0.94 green:0.27 blue:0.27 alpha:1.0];
    _titleLabel.textColor = [UIColor whiteColor];
    _titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightMedium];
    _titleLabel.textAlignment = NSTextAlignmentCenter;
    _titleLabel.layer.cornerRadius = 10;
    _titleLabel.clipsToBounds = YES;
    _titleLabel.hidden = YES;
    [self addSubview:_titleLabel];
    return self;
}

- (CGFloat)angleForIndex:(NSInteger)i {
    NSInteger n = _bubbles.count;
    CGFloat t = n > 1 ? (i - (n - 1) / 2.0) / ((n - 1) / 2.0) : 0; // -1...1
    return t * 70.0 * M_PI / 180.0;
}

- (CGPoint)pointAtAngle:(CGFloat)angle radius:(CGFloat)radius {
    return CGPointMake(_center.x + _fan * radius * cos(angle), _center.y + radius * sin(angle));
}

- (void)showAt:(CGPoint)origin {
    CGRect bounds = self.superview.bounds;
    self.frame = bounds;
    CGFloat margin = MLSubRingRadius * sin(70.0 * M_PI / 180.0) + MLBubbleSize / 2 + 4;
    BOOL leftSide = origin.x < bounds.size.width / 2;
    _fan = leftSide ? 1 : -1;
    _center = CGPointMake(leftSide ? 27 : bounds.size.width - 27, MIN(MAX(origin.y, margin), bounds.size.height - margin));
    for (NSInteger i = 0; i < (NSInteger)_bubbles.count; i++) {
        _bubbles[i].center = [self pointAtAngle:[self angleForIndex:i] radius:MLRingRadius];
    }
    [_haptic prepare];
}

// Lays the children of item `index` on an outer arc, centered on it but kept on screen
- (void)openSubMenu:(NSInteger)index {
    [_subBubbles makeObjectsPerformSelector:@selector(removeFromSuperview)];
    [_subBubbles removeAllObjects];
    if (index < 0) {
        return;
    }
    NSArray<NSDictionary *> *children = _items[index][@"children"];
    CGFloat step = (MLBubbleSize + 8) / MLSubRingRadius;
    CGFloat span = step * MAX((NSInteger)children.count - 1, 0);
    CGFloat maxAngle = 70.0 * M_PI / 180.0;
    CGFloat start = MAX(-maxAngle, MIN([self angleForIndex:index] - span / 2, maxAngle - span));
    for (NSInteger i = 0; i < (NSInteger)children.count; i++) {
        UIView *bubble = [self bubbleWithSymbol:children[i][@"icon"]];
        bubble.center = [self pointAtAngle:start + i * step radius:MLSubRingRadius];
        [_subBubbles addObject:bubble];
    }
}

- (NSInteger)indexIn:(NSArray<UIView *> *)bubbles near:(CGPoint)p within:(CGFloat)best {
    NSInteger found = -1;
    for (NSInteger i = 0; i < (NSInteger)bubbles.count; i++) {
        CGFloat d = hypot(p.x - bubbles[i].center.x, p.y - bubbles[i].center.y);
        if (d < best) {
            best = d;
            found = i;
        }
    }
    return found;
}

- (void)trackTouch:(CGPoint)p {
    NSInteger child = [self indexIn:_subBubbles near:p within:30];
    NSInteger parent = child < 0 ? [self indexIn:_bubbles near:p within:34] : -1;
    // While a sub-menu is open, the finger may brush a neighbour on its way to it:
    // only switch if it lands squarely on that other bubble
    if (parent >= 0 && parent != _parent && _subBubbles.count > 0) {
        parent = [self indexIn:_bubbles near:p within:22];
    }
    BOOL onParent = parent >= 0;
    if (!onParent) {
        parent = (child >= 0 || _subBubbles.count > 0) ? _parent : -1;
    }
    if (parent == _parent && child == _child && onParent == _onParent) {
        return;
    }
    if (parent != _parent) {
        [self openSubMenu:parent];
    }
    _parent = parent;
    _child = child;
    _onParent = onParent;
    [_haptic selectionChanged];

    for (NSInteger i = 0; i < (NSInteger)_bubbles.count; i++) {
        [self highlight:_bubbles[i] on:(i == _parent)];
    }
    for (NSInteger i = 0; i < (NSInteger)_subBubbles.count; i++) {
        [self highlight:_subBubbles[i] on:(i == _child)];
    }

    NSString *title = nil;
    if (_child >= 0) {
        title = _items[_parent][@"children"][_child][@"title"];
    } else if (_parent >= 0) {
        title = _items[_parent][@"title"];
    }
    _titleLabel.hidden = (title == nil);
    if (title != nil) {
        _titleLabel.text = title;
        [_titleLabel sizeToFit];
        CGRect f = _titleLabel.frame;
        f.size = CGSizeMake(f.size.width + 24, 32);
        f.origin = CGPointMake((self.bounds.size.width - f.size.width) / 2, self.superview.safeAreaInsets.top + 12);
        _titleLabel.frame = f;
    }
}

- (void)highlight:(UIView *)bubble on:(BOOL)on {
    [UIView animateWithDuration:0.12 animations:^{
        bubble.transform = on ? CGAffineTransformMakeScale(1.3, 1.3) : CGAffineTransformIdentity;
        bubble.layer.borderWidth = on ? 3 : 0;
    }];
}

- (dispatch_block_t)finish {
    [self removeFromSuperview];
    if (_child >= 0) {
        return _items[_parent][@"children"][_child][@"action"];
    }
    return (_onParent && _parent >= 0) ? _items[_parent][@"action"] : nil;
}
@end

// Two fingers in trackpad mode: pinching zooms the picture, dragging moves it when it is zoomed
// or partly under the keyboard. Otherwise it fails and the fingers scroll the PC. Never both.
@interface MLTwoFingerRecognizer : UIGestureRecognizer
@property (nonatomic, copy) BOOL (^wantsDrag)(void);
@property (nonatomic, copy) BOOL (^allowsZoom)(void);
@property (nonatomic, readonly) CGFloat factor; // spread since the last call
@property (nonatomic, readonly) CGPoint focus;  // middle of the fingers
@property (nonatomic, readonly) CGPoint delta;  // its movement since the last call
@end

@implementation MLTwoFingerRecognizer {
    NSMutableArray<UITouch *> *_fingers;
    CGFloat _startDistance, _distance;
    CGPoint _startCenter, _center;
}

- (void)reset {
    [super reset];
    _fingers = nil;
}

- (void)measure:(CGFloat *)distance center:(CGPoint *)center {
    CGPoint a = [_fingers[0] locationInView:self.view];
    CGPoint b = [_fingers[1] locationInView:self.view];
    *distance = hypot(a.x - b.x, a.y - b.y);
    *center = CGPointMake((a.x + b.x) / 2, (a.y + b.y) / 2);
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (_fingers == nil) {
        _fingers = [NSMutableArray array];
    }
    NSUInteger before = _fingers.count;
    [_fingers addObjectsFromArray:touches.allObjects];
    if (_fingers.count == 2 && before < 2) {
        [self measure:&_startDistance center:&_startCenter];
        _distance = _startDistance;
        _center = _startCenter;
    } else if (_fingers.count > 2 && self.state == UIGestureRecognizerStatePossible) {
        self.state = UIGestureRecognizerStateFailed;
    }
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (_fingers.count < 2) {
        return;
    }
    CGFloat distance;
    CGPoint center;
    [self measure:&distance center:&center];

    if (self.state == UIGestureRecognizerStatePossible) {
        // Same rule as Zoom.gesture() in the Android app, which has the tests
        CGFloat spread = fabs(distance - _startDistance);
        CGFloat travel = hypot(center.x - _startCenter.x, center.y - _startCenter.y);
        const CGFloat slop = 10;
        BOOL drag = travel > slop && travel > spread;
        if (!drag && !(spread > 2 * slop && spread > travel)) {
            return;
        }
        if (!(drag ? self.wantsDrag() : self.allowsZoom())) {
            self.state = UIGestureRecognizerStateFailed;
            return;
        }
        self.state = UIGestureRecognizerStateBegan;
    } else {
        self.state = UIGestureRecognizerStateChanged;
    }

    _factor = _distance > 0 ? distance / _distance : 1;
    _focus = center;
    _delta = CGPointMake(center.x - _center.x, center.y - _center.y);
    _distance = distance;
    _center = center;
}

- (void)finishWith:(UIGestureRecognizerState)state {
    if (self.state == UIGestureRecognizerStatePossible) {
        self.state = UIGestureRecognizerStateFailed;
    } else if (self.state == UIGestureRecognizerStateBegan || self.state == UIGestureRecognizerStateChanged) {
        self.state = state;
    }
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self finishWith:UIGestureRecognizerStateEnded];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self finishWith:UIGestureRecognizerStateCancelled];
}
@end

#endif

// Session stopped because the app was left, to be started again when the user comes back
static BOOL interrupted;
static BOOL resuming;
static int remoteScreen; // PC screen chosen in the menu, 0 = the first one

@implementation StreamFrameViewController {
    ControllerSupport *_controllerSupport;
    StreamManager *_streamMan;
    TemporarySettings *_settings;
    NSTimer *_inactivityTimer;
    NSTimer *_statsUpdateTimer;
    UITapGestureRecognizer *_menuTapGestureRecognizer;
    UITapGestureRecognizer *_menuDoubleTapGestureRecognizer;
    UITapGestureRecognizer *_playPauseTapGestureRecognizer;
    UITextView *_overlayView;
    UILabel *_stageLabel;
    UILabel *_tipLabel;
    UIActivityIndicatorView *_spinner;
    StreamView *_streamView;
    UIScrollView *_scrollView;
    BOOL _userIsInteracting;
    CGSize _keyboardSize;
    CGSize _layoutSize;
    CGFloat _zoomScale;   // pinch zoom in trackpad mode
    CGPoint _zoomOffset;  // of the zoomed picture's centre
    CGFloat _shift;       // how far the keyboard pushed the picture up (negative)
    BOOL _videoShown;
#if !TARGET_OS_TV
    UIBackgroundTaskIdentifier _backgroundTask;
#endif
    
#if !TARGET_OS_TV
    UIScreenEdgePanGestureRecognizer *_leftMenuSwipeRecognizer;
    UIScreenEdgePanGestureRecognizer *_menuSwipeRecognizer;
    MLRadialMenu *_radialMenu;
    UIPanGestureRecognizer *_keyboardPanRecognizer;
    CGFloat _keyboardMaxShift;
#endif
}

+ (BOOL)takeInterruptedSession {
    BOOL was = interrupted;
    interrupted = NO;
    resuming = was;
    return was;
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    
#if !TARGET_OS_TV
    [[self revealViewController] setPrimaryViewController:self];
#endif
}

#if TARGET_OS_TV
- (void)controllerPauseButtonPressed:(id)sender { }
- (void)controllerPauseButtonDoublePressed:(id)sender {
    Log(LOG_I, @"Menu double-pressed -- backing out of stream");
    [self returnToMainFrame];
}
- (void)controllerPlayPauseButtonPressed:(id)sender {
    Log(LOG_I, @"Play/Pause button pressed -- backing out of stream");
    [self returnToMainFrame];
}
#endif


- (void)viewDidLoad
{
    [super viewDidLoad];
    
    [self.navigationController setNavigationBarHidden:YES animated:YES];
    
    [UIApplication sharedApplication].idleTimerDisabled = YES;
    
    _settings = [[[DataManager alloc] init] getSettings];
    _zoomScale = 1;
    if (!resuming) {
        remoteScreen = 0;
    }
#if !TARGET_OS_TV
    _backgroundTask = UIBackgroundTaskInvalid;
    // On the desktop the pointer stays on the screen being watched; games need it free
    [RelativeTouchHandler setConfined:[@[@"desktop", @"bureau"] containsObject:self.streamConfig.appName.lowercaseString]];
#endif
    
    _stageLabel = [[UILabel alloc] init];
    [_stageLabel setUserInteractionEnabled:NO];
    [_stageLabel setText:[NSString stringWithFormat:@"Starting %@...", self.streamConfig.appName]];
    [_stageLabel sizeToFit];
    _stageLabel.textAlignment = NSTextAlignmentCenter;
    _stageLabel.textColor = [UIColor whiteColor];
    _stageLabel.center = CGPointMake(self.view.frame.size.width / 2, self.view.frame.size.height / 2);
    
    _spinner = [[UIActivityIndicatorView alloc] init];
    [_spinner setUserInteractionEnabled:NO];
#if TARGET_OS_TV
    [_spinner setActivityIndicatorViewStyle:UIActivityIndicatorViewStyleWhiteLarge];
#else
    [_spinner setActivityIndicatorViewStyle:UIActivityIndicatorViewStyleWhite];
#endif
    [_spinner sizeToFit];
    [_spinner startAnimating];
    _spinner.center = CGPointMake(self.view.frame.size.width / 2, self.view.frame.size.height / 2 - _stageLabel.frame.size.height - _spinner.frame.size.height);
    
    _controllerSupport = [[ControllerSupport alloc] initWithConfig:self.streamConfig delegate:self];
    _inactivityTimer = nil;
    
    _streamView = [[StreamView alloc] initWithFrame:self.view.frame];
    [_streamView setupStreamView:_controllerSupport interactionDelegate:self config:self.streamConfig];
    
#if TARGET_OS_TV
    if (!_menuTapGestureRecognizer || !_menuDoubleTapGestureRecognizer || !_playPauseTapGestureRecognizer) {
        _menuTapGestureRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(controllerPauseButtonPressed:)];
        _menuTapGestureRecognizer.allowedPressTypes = @[@(UIPressTypeMenu)];

        _playPauseTapGestureRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(controllerPlayPauseButtonPressed:)];
        _playPauseTapGestureRecognizer.allowedPressTypes = @[@(UIPressTypePlayPause)];
        
        _menuDoubleTapGestureRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(controllerPauseButtonDoublePressed:)];
        _menuDoubleTapGestureRecognizer.numberOfTapsRequired = 2;
        [_menuTapGestureRecognizer requireGestureRecognizerToFail:_menuDoubleTapGestureRecognizer];
        _menuDoubleTapGestureRecognizer.allowedPressTypes = @[@(UIPressTypeMenu)];
    }
    
    [self.view addGestureRecognizer:_menuTapGestureRecognizer];
    [self.view addGestureRecognizer:_menuDoubleTapGestureRecognizer];
    [self.view addGestureRecognizer:_playPauseTapGestureRecognizer];

#else
    // Same menu from both sides; disconnecting is its last bubble
    _leftMenuSwipeRecognizer = [[UIScreenEdgePanGestureRecognizer alloc] initWithTarget:self action:@selector(menuSwiped:)];
    _leftMenuSwipeRecognizer.edges = UIRectEdgeLeft;
    _leftMenuSwipeRecognizer.delaysTouchesBegan = YES; // the swipe must not move the PC pointer
    _leftMenuSwipeRecognizer.delaysTouchesEnded = NO;
    
    [self.view addGestureRecognizer:_leftMenuSwipeRecognizer];

    _menuSwipeRecognizer = [[UIScreenEdgePanGestureRecognizer alloc] initWithTarget:self action:@selector(menuSwiped:)];
    _menuSwipeRecognizer.edges = UIRectEdgeRight;
    _menuSwipeRecognizer.delaysTouchesBegan = YES;
    _menuSwipeRecognizer.delaysTouchesEnded = NO;

    [self.view addGestureRecognizer:_menuSwipeRecognizer];

    // Touch mode: pinch zoom is the scroll view's. Trackpad mode: ours, which also drags
    if (!_settings.absoluteTouchMode) {
        __weak StreamFrameViewController *weakSelf = self;
        MLTwoFingerRecognizer *twoFingers = [[MLTwoFingerRecognizer alloc] initWithTarget:self action:@selector(twoFingers:)];
        twoFingers.delaysTouchesEnded = NO;
        twoFingers.wantsDrag = ^BOOL { return [weakSelf wantsDrag]; };
        twoFingers.allowsZoom = ^BOOL { return [weakSelf allowsZoom]; };
        [self.view addGestureRecognizer:twoFingers];
    }

    // Only enabled in touch mode while the keyboard is open (see keyboardWillChangeFrame:)
    _keyboardPanRecognizer = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(keyboardPanned:)];
    _keyboardPanRecognizer.minimumNumberOfTouches = 2;
    _keyboardPanRecognizer.maximumNumberOfTouches = 2;
    _keyboardPanRecognizer.enabled = NO;

    [self.view addGestureRecognizer:_keyboardPanRecognizer];
#endif
    
    _tipLabel = [[UILabel alloc] init];
    [_tipLabel setUserInteractionEnabled:NO];
    
#if TARGET_OS_TV
    [_tipLabel setText:@"Tip: Tap the Play/Pause button on the Apple TV Remote to disconnect from your PC"];
#else
    [_tipLabel setText:@"Tip: Swipe from the left or right edge to open the menu"];
#endif
    
    [_tipLabel sizeToFit];
    _tipLabel.textColor = [UIColor whiteColor];
    _tipLabel.textAlignment = NSTextAlignmentCenter;
    _tipLabel.center = CGPointMake(self.view.frame.size.width / 2, self.view.frame.size.height * 0.9);
    
    _streamMan = [[StreamManager alloc] initWithConfig:self.streamConfig
                                            renderView:_streamView
                                   connectionCallbacks:self];
    NSOperationQueue* opQueue = [[NSOperationQueue alloc] init];
    [opQueue addOperation:_streamMan];
    
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(applicationWillResignActive:)
                                                 name:UIApplicationWillResignActiveNotification
                                               object:nil];
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(applicationDidBecomeActive:)
                                                 name: UIApplicationDidBecomeActiveNotification
                                               object: nil];
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(applicationDidEnterBackground:)
                                                 name: UIApplicationDidEnterBackgroundNotification
                                               object: nil];

#if !TARGET_OS_TV
    // Keep the whole PC screen visible above the on-screen keyboard
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(keyboardWillChangeFrame:)
                                                 name: UIKeyboardWillChangeFrameNotification
                                               object: nil];
#endif
    
    // Only enable scroll and zoom in absolute touch mode
    if (_settings.absoluteTouchMode) {
        _scrollView = [[UIScrollView alloc] initWithFrame:self.view.frame];
#if !TARGET_OS_TV
        [_scrollView.panGestureRecognizer setMinimumNumberOfTouches:2];
#endif
        [_scrollView setShowsHorizontalScrollIndicator:NO];
        [_scrollView setShowsVerticalScrollIndicator:NO];
        [_scrollView setDelegate:self];
        [_scrollView setMaximumZoomScale:10.0f];
        
        // Add StreamView inside a UIScrollView for absolute mode
        [_scrollView addSubview:_streamView];
        [self.view addSubview:_scrollView];
    }
    else {
        // Add StreamView directly in relative mode
        [self.view addSubview:_streamView];
    }
    
    [self.view addSubview:_stageLabel];
    [self.view addSubview:_spinner];
    [self.view addSubview:_tipLabel];
}

- (UIView *)viewForZoomingInScrollView:(UIScrollView *)scrollView {
    return _streamView;
}

- (void)willMoveToParentViewController:(UIViewController *)parent {
    // Only cleanup when we're being destroyed
    if (parent == nil) {
        [_controllerSupport cleanup];
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        [_streamMan stopStream];
        if (_inactivityTimer != nil) {
            [_inactivityTimer invalidate];
            _inactivityTimer = nil;
        }
        [[NSNotificationCenter defaultCenter] removeObserver:self];
    }
}

#if !TARGET_OS_TV
// Keyboard shown: the stream keeps its size and slides up so the bottom of the PC
// screen sits above the keyboard. A two-finger drag then slides it (like AnyDesk).
- (void)keyboardWillChangeFrame:(NSNotification *)notification {
    CGRect end = [[notification.userInfo objectForKey:UIKeyboardFrameEndUserInfoKey] CGRectValue];
    CGFloat height = self.view.bounds.size.height;
    CGFloat keyboardHeight = MAX(0, height - [self.view convertRect:end fromView:nil].origin.y);

    // Only slide as far as needed to uncover the bottom of the video (it's letterboxed in portrait)
    CGFloat videoHeight = MIN(height, self.view.bounds.size.width * self.streamConfig.height / self.streamConfig.width);
    CGFloat videoBottom = (height + videoHeight) / 2;
    _keyboardMaxShift = keyboardHeight > 0 ? MAX(0, MIN(keyboardHeight, videoBottom - (height - keyboardHeight))) : 0;

    _keyboardPanRecognizer.enabled = _scrollView != nil && _keyboardMaxShift > 0;
    _scrollView.scrollEnabled = _keyboardMaxShift == 0; // its two-finger pan would steal ours

    _shift = -_keyboardMaxShift;
    NSTimeInterval duration = [[notification.userInfo objectForKey:UIKeyboardAnimationDurationUserInfoKey] doubleValue];
    [UIView animateWithDuration:duration animations:^{
        [self placeStream];
    }];
}

- (void)keyboardPanned:(UIPanGestureRecognizer *)gesture {
    _shift = MAX(-_keyboardMaxShift, MIN(0, _shift + [gesture translationInView:self.view].y));
    [self placeStream];
    [gesture setTranslation:CGPointZero inView:self.view];
}

- (BOOL)allowsZoom {
    // Two thumbs on the on-screen gamepad are not a pinch
    return [_streamView getCurrentOscState] == OnScreenControlsLevelOff;
}

- (BOOL)wantsDrag {
    return _keyboardMaxShift > 0 || (_zoomScale > 1 && [self allowsZoom]);
}

- (void)twoFingers:(MLTwoFingerRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan && gesture.state != UIGestureRecognizerStateChanged) {
        return;
    }
    CGSize size = self.view.bounds.size;
    CGFloat scale = [self allowsZoom] ? MAX(1, MIN(5, _zoomScale * gesture.factor)) : 1;
    CGFloat ratio = scale / _zoomScale;
    _zoomScale = scale;

    // The point between the fingers stays under them
    CGFloat x = gesture.focus.x - size.width / 2;
    CGFloat y = gesture.focus.y - size.height / 2 - _shift;
    CGFloat maxX = (scale - 1) * size.width / 2;
    CGFloat maxY = (scale - 1) * size.height / 2;
    _zoomOffset.x = MAX(-maxX, MIN(maxX, x - (x - _zoomOffset.x) * ratio + gesture.delta.x));
    CGFloat wantedY = y - (y - _zoomOffset.y) * ratio + gesture.delta.y;
    _zoomOffset.y = MAX(-maxY, MIN(maxY, wantedY));
    // What the zoomed picture can't absorb slides it above the keyboard
    _shift = MAX(-_keyboardMaxShift, MIN(0, _shift + wantedY - _zoomOffset.y));
    [self placeStream];
}
#endif

- (void)placeStream {
    UIView *content = _scrollView ? (UIView *)_scrollView : (UIView *)_streamView;
    content.transform = CGAffineTransformMake(_zoomScale, 0, 0, _zoomScale, _zoomOffset.x, _zoomOffset.y + _shift);
}

- (void)resetZoom {
    _zoomScale = 1;
    _zoomOffset = CGPointZero;
    _scrollView.zoomScale = 1;
    [self placeStream];
}

// Turning the phone: start again from the whole screen
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGSize size = self.view.bounds.size;
    if (CGSizeEqualToSize(size, _layoutSize)) {
        return;
    }
    _layoutSize = size;
    [self resetZoom];

    // bounds and center, not frame: the keyboard may have a transform on the view
    UIView *content = _scrollView ? (UIView *)_scrollView : (UIView *)_streamView;
    content.bounds = CGRectMake(0, 0, size.width, size.height);
    content.center = CGPointMake(size.width / 2, size.height / 2);
    if (_scrollView) {
        _streamView.frame = content.bounds;
        _scrollView.contentSize = size;
    }

    _stageLabel.center = CGPointMake(size.width / 2, size.height / 2);
    _spinner.center = CGPointMake(size.width / 2, size.height / 2 - _stageLabel.frame.size.height - _spinner.frame.size.height);
    _tipLabel.numberOfLines = 0;
    CGSize tip = [_tipLabel sizeThatFits:CGSizeMake(size.width - 32, CGFLOAT_MAX)];
    _tipLabel.bounds = CGRectMake(0, 0, tip.width, tip.height);
    _tipLabel.center = CGPointMake(size.width / 2, size.height * 0.9);
}

- (void)updateStatsOverlay {
    NSString* overlayText = [self->_streamMan getStatsOverlayText];
    
    dispatch_async(dispatch_get_main_queue(), ^{
        [self updateOverlayText:overlayText];
    });
}

- (void)updateOverlayText:(NSString*)text {
    if (_overlayView == nil) {
        _overlayView = [[UITextView alloc] init];
#if !TARGET_OS_TV
        [_overlayView setEditable:NO];
#endif
        [_overlayView setUserInteractionEnabled:NO];
        [_overlayView setSelectable:NO];
        [_overlayView setScrollEnabled:NO];
        
        // HACK: If not using stats overlay, center the text
        if (_statsUpdateTimer == nil) {
            [_overlayView setTextAlignment:NSTextAlignmentCenter];
        }
        
        [_overlayView setTextColor:[UIColor lightGrayColor]];
        [_overlayView setBackgroundColor:[UIColor blackColor]];
#if TARGET_OS_TV
        [_overlayView setFont:[UIFont systemFontOfSize:24]];
#else
        [_overlayView setFont:[UIFont systemFontOfSize:12]];
#endif
        [_overlayView setAlpha:0.5];
        [self.view addSubview:_overlayView];
    }
    
    if (text != nil) {
        // We set our bounds to the maximum width in order to work around a bug where
        // sizeToFit interacts badly with the UITextView's line breaks, causing the
        // width to get smaller and smaller each time as more line breaks are inserted.
        [_overlayView setBounds:CGRectMake(self.view.frame.origin.x,
                                           _overlayView.frame.origin.y,
                                           self.view.frame.size.width,
                                           _overlayView.frame.size.height)];
        [_overlayView setText:text];
        [_overlayView sizeToFit];
        CGFloat top = 0;
        if (@available(iOS 11.0, tvOS 11.0, *)) {
            top = self.view.safeAreaInsets.top;
        }
        [_overlayView setCenter:CGPointMake(self.view.frame.size.width / 2, top + _overlayView.frame.size.height / 2)];
        [_overlayView setHidden:NO];
    }
    else {
        [_overlayView setHidden:YES];
    }
}

- (void) returnToMainFrame {
    // Reset display mode back to default
    [self updatePreferredDisplayMode:NO];
    
    [_statsUpdateTimer invalidate];
    _statsUpdateTimer = nil;
    
    [self.navigationController popToRootViewControllerAnimated:YES];
}

// This will fire if the user opens control center or gets a low battery message
- (void)applicationWillResignActive:(NSNotification *)notification {
    if (_inactivityTimer != nil) {
        [_inactivityTimer invalidate];
    }
    
#if !TARGET_OS_TV
    // Terminate the stream if the app is inactive for 60 seconds
    Log(LOG_I, @"Starting inactivity termination timer");
    _inactivityTimer = [NSTimer scheduledTimerWithTimeInterval:60
                                                      target:self
                                                    selector:@selector(inactiveTimerExpired:)
                                                    userInfo:nil
                                                     repeats:NO];
#endif
}

- (void)inactiveTimerExpired:(NSTimer*)timer {
    Log(LOG_I, @"Terminating stream after inactivity");

    [self returnToMainFrame];
    
    _inactivityTimer = nil;
}

- (void)applicationDidBecomeActive:(NSNotification *)notification {
    // Stop the background timer, since we're foregrounded again
    if (_inactivityTimer != nil) {
        Log(LOG_I, @"Stopping inactivity timer after becoming active again");
        [_inactivityTimer invalidate];
        _inactivityTimer = nil;
    }
#if !TARGET_OS_TV
    [self endBackgroundTask];
#endif
}

#if !TARGET_OS_TV
- (void)endBackgroundTask {
    if (_backgroundTask != UIBackgroundTaskInvalid) {
        [[UIApplication sharedApplication] endBackgroundTask:_backgroundTask];
        _backgroundTask = UIBackgroundTaskInvalid;
    }
}

// Away too long: stop the stream, and remember to start it again on return
- (void)suspendStream {
    if (_backgroundTask == UIBackgroundTaskInvalid) {
        return;
    }
    Log(LOG_I, @"Suspending the stream until the app comes back");
    interrupted = YES;
    [_inactivityTimer invalidate];
    _inactivityTimer = nil;
    [self returnToMainFrame];
    // A moment for the disconnection to leave the phone
    UIBackgroundTaskIdentifier task = _backgroundTask;
    _backgroundTask = UIBackgroundTaskInvalid;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [[UIApplication sharedApplication] endBackgroundTask:task];
    });
}
#endif

// This fires when the home button is pressed
- (void)applicationDidEnterBackground:(UIApplication *)application {
    if (_inactivityTimer != nil) {
        [_inactivityTimer invalidate];
        _inactivityTimer = nil;
    }
    
#if !TARGET_OS_TV
    // Keep the session open for a quick look at another app: iOS grants about 30 s
    __weak StreamFrameViewController *weakSelf = self;
    [self endBackgroundTask];
    _backgroundTask = [[UIApplication sharedApplication] beginBackgroundTaskWithName:@"KDesk session" expirationHandler:^{
        [weakSelf suspendStream];
    }];
    if (_backgroundTask != UIBackgroundTaskInvalid) {
        _inactivityTimer = [NSTimer scheduledTimerWithTimeInterval:30
                                                            target:self
                                                          selector:@selector(suspendStream)
                                                          userInfo:nil
                                                           repeats:NO];
        return;
    }
#endif
    [self returnToMainFrame];
}

#if !TARGET_OS_TV
// Side-edge swipe: show the radial menu, track the finger, run the item under it on release.
- (void)menuSwiped:(UIScreenEdgePanGestureRecognizer *)gesture {
    CGPoint p = [gesture locationInView:self.view];
    switch (gesture.state) {
        case UIGestureRecognizerStateBegan:
            [_radialMenu removeFromSuperview];
            _radialMenu = [[MLRadialMenu alloc] initWithItems:[self menuItems]];
            [self.view addSubview:_radialMenu];
            [_radialMenu showAt:p];
            break;
        case UIGestureRecognizerStateChanged:
            [_radialMenu trackTouch:p];
            break;
        case UIGestureRecognizerStateEnded: {
            dispatch_block_t action = [_radialMenu finish];
            _radialMenu = nil;
            if (action) {
                action();
            }
            break;
        }
        default: // cancelled / failed
            [_radialMenu finish];
            _radialMenu = nil;
            break;
    }
}

- (NSArray<NSDictionary *> *)menuItems {
    __weak StreamFrameViewController *weakSelf = self;
    __weak StreamView *view = _streamView;

    // Sunshine's built-in shortcut Ctrl+Alt+Shift+F(n) switches the captured display
    // without dropping the stream (F1 = first display).
    // ponytail: the protocol doesn't tell us how many screens the PC has, so offer 3
    NSMutableArray *screens = [NSMutableArray array];
    for (int i = 0; i < 3; i++) {
        [screens addObject:@{@"icon": [NSString stringWithFormat:@"%d.square", i + 1],
                             @"title": [NSString stringWithFormat:@"Écran %d", i + 1],
                             @"action": ^{
                                 remoteScreen = i;
                                 [view sendKeyCombo:@[@0xA2, @0xA4, @0xA0, @(0x70 + i)]];
                             }}];
    }

    // Windows virtual-key codes: Ctrl A2, Shift A0, Alt A4, Win 5B, Esc 1B, Tab 09, F4 73, D 44, L 4C
    NSDictionary *(^combo)(NSString *, NSString *, NSArray *) = ^(NSString *icon, NSString *title, NSArray *keys) {
        return @{@"icon": icon, @"title": title, @"action": ^{ [view sendKeyCombo:keys]; }};
    };
    NSArray *actions = @[
        combo(@"list.bullet.rectangle", @"Gestionnaire des tâches", @[@0xA2, @0xA0, @0x1B]),
        combo(@"rectangle.on.rectangle", @"Alt+Tab", @[@0xA4, @0x09]),
        combo(@"square.grid.2x2", @"Menu Démarrer", @[@0x5B]),
        combo(@"folder", @"Explorateur de fichiers", @[@0x5B, @0x45]),
        combo(@"desktopcomputer", @"Afficher le bureau", @[@0x5B, @0x44]),
        combo(@"lock", @"Verrouiller la session", @[@0x5B, @0x4C]),
        combo(@"xmark.square", @"Fermer la fenêtre", @[@0xA4, @0x73]),
    ];

    // On-screen gamepad, switchable during the session whatever the saved setting says
    ControllerSupport *support = _controllerSupport;
    BOOL gamepadShown = [view getCurrentOscState] != OnScreenControlsLevelOff;
    NSArray *keyboardItems = @[
        @{@"icon": @"keyboard", @"title": @"Clavier", @"action": ^{ [view toggleKeyboard]; }},
        @{@"icon": @"doc.on.clipboard", @"title": @"Coller le texte du téléphone", @"action": ^{ [view pasteFromPhone]; }},
        @{@"icon": @"gamecontroller",
          @"title": gamepadShown ? @"Masquer la manette" : @"Afficher la manette",
          @"action": ^{
              [weakSelf resetZoom];
              [support setOscEnabled:!gamepadShown];
              [view setOnScreenControlsLevel:gamepadShown ? OnScreenControlsLevelOff : OnScreenControlsLevelFull];
          }},
    ];

    NSMutableArray *session = [NSMutableArray arrayWithObject:
        @{@"icon": @"chart.bar",
          @"title": (_statsUpdateTimer != nil) ? @"Masquer les statistiques" : @"Afficher les statistiques",
          @"action": ^{ [weakSelf toggleStatsOverlay]; }}];
    if (!_settings.absoluteTouchMode) {
        BOOL confined = [RelativeTouchHandler isConfined];
        [session addObject:@{@"icon": @"cursorarrow",
                             @"title": confined ? @"Souris libre (pour les jeux)" : @"Souris limitée à cet écran",
                             @"action": ^{ [RelativeTouchHandler setConfined:!confined]; }}];
    }

    return @[
        @{@"icon": @"gearshape", @"title": @"Paramètres de session", @"children": session},
        @{@"icon": @"display", @"title": @"Sélectionner le moniteur distant", @"children": screens},
        @{@"icon": @"keyboard", @"title": @"Clavier et manette", @"children": keyboardItems},
        @{@"icon": @"bolt.fill", @"title": @"Actions", @"children": actions},
        @{@"icon": @"xmark", @"title": @"Fermer la session", @"action": ^{ [weakSelf returnToMainFrame]; }},
    ];
}

- (void)toggleStatsOverlay {
    if (_statsUpdateTimer != nil) {
        [_statsUpdateTimer invalidate];
        _statsUpdateTimer = nil;
        [self updateOverlayText:nil];
    } else {
        _statsUpdateTimer = [NSTimer scheduledTimerWithTimeInterval:1.0f
                                                             target:self
                                                           selector:@selector(updateStatsOverlay)
                                                           userInfo:nil
                                                            repeats:YES];
    }
}
#endif

- (void) connectionStarted {
    Log(LOG_I, @"Connection started");
    dispatch_async(dispatch_get_main_queue(), ^{
        // Leave the spinner spinning until it's obscured by
        // the first frame of video.
        self->_stageLabel.hidden = YES;
        self->_tipLabel.hidden = YES;
        
        [self->_streamView showOnScreenControls];
        
        [self->_controllerSupport connectionEstablished];
        
        if (self->_settings.statsOverlay) {
            self->_statsUpdateTimer = [NSTimer scheduledTimerWithTimeInterval:1.0f
                                                                       target:self
                                                                     selector:@selector(updateStatsOverlay)
                                                                     userInfo:nil
                                                                      repeats:YES];
        }
    });
}

- (void)connectionTerminated:(int)errorCode {
    Log(LOG_I, @"Connection terminated: %d", errorCode);
    
    unsigned int portFlags = LiGetPortFlagsFromTerminationErrorCode(errorCode);
    unsigned int portTestResults = LiTestClientConnectivity(CONN_TEST_SERVER, 443, portFlags);
    
    dispatch_async(dispatch_get_main_queue(), ^{
        // Allow the display to go to sleep now
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        
        NSString* title;
        NSString* message;
        
        if (portTestResults != ML_TEST_RESULT_INCONCLUSIVE && portTestResults != 0) {
            title = @"Connection Error";
            message = @"Your device's network connection is blocking Moonlight. Streaming may not work while connected to this network.";
        }
        else {
            switch (errorCode) {
                case ML_ERROR_GRACEFUL_TERMINATION:
                    [self returnToMainFrame];
                    return;
                    
                case ML_ERROR_NO_VIDEO_TRAFFIC:
                    title = @"Connection Error";
                    message = @"No video received from host.";
                    if (portFlags != 0) {
                        char failingPorts[256];
                        LiStringifyPortFlags(portFlags, "\n", failingPorts, sizeof(failingPorts));
                        message = [message stringByAppendingString:[NSString stringWithFormat:@"\n\nCheck your firewall and port forwarding rules for port(s):\n%s", failingPorts]];
                    }
                    break;
                    
                case ML_ERROR_NO_VIDEO_FRAME:
                    title = @"Connection Error";
                    message = @"Your network connection isn't performing well. Reduce your video bitrate setting or try a faster connection.";
                    break;
                    
                case ML_ERROR_UNEXPECTED_EARLY_TERMINATION:
                case ML_ERROR_PROTECTED_CONTENT:
                    title = @"Connection Error";
                    message = @"Something went wrong on your host PC when starting the stream.\n\nMake sure you don't have any DRM-protected content open on your host PC. You can also try restarting your host PC.\n\nIf the issue persists, try reinstalling your GPU drivers and GeForce Experience.";
                    break;
                    
                case ML_ERROR_FRAME_CONVERSION:
                    title = @"Connection Error";
                    message = @"The host PC reported a fatal video encoding error.\n\nTry disabling HDR mode, changing the streaming resolution, or changing your host PC's display resolution.";
                    break;
                    
                default:
                {
                    NSString* errorString;
                    if (abs(errorCode) > 1000) {
                        // We'll assume large errors are hex values
                        errorString = [NSString stringWithFormat:@"%08X", (uint32_t)errorCode];
                    }
                    else {
                        // Smaller values will just be printed as decimal (probably errno.h values)
                        errorString = [NSString stringWithFormat:@"%d", errorCode];
                    }
                    
                    title = @"Connection Terminated";
                    message = [NSString stringWithFormat: @"The connection was terminated\n\nError code: %@", errorString];
                    break;
                }
            }
        }
        
        UIAlertController* conTermAlert = [UIAlertController alertControllerWithTitle:title
                                                                              message:message
                                                                       preferredStyle:UIAlertControllerStyleAlert];
        [Utils addHelpOptionToDialog:conTermAlert];
        [conTermAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [self returnToMainFrame];
        }]];
        [self presentViewController:conTermAlert animated:YES completion:nil];
    });

    [_streamMan stopStream];
}

- (void) stageStarting:(const char*)stageName {
    Log(LOG_I, @"Starting %s", stageName);
    dispatch_async(dispatch_get_main_queue(), ^{
        NSString* lowerCase = [NSString stringWithFormat:@"%s in progress...", stageName];
        NSString* titleCase = [[[lowerCase substringToIndex:1] uppercaseString] stringByAppendingString:[lowerCase substringFromIndex:1]];
        [self->_stageLabel setText:titleCase];
        [self->_stageLabel sizeToFit];
        self->_stageLabel.center = CGPointMake(self.view.frame.size.width / 2, self->_stageLabel.center.y);
    });
}

- (void) stageComplete:(const char*)stageName {
}

- (void) stageFailed:(const char*)stageName withError:(int)errorCode portTestFlags:(int)portTestFlags {
    Log(LOG_I, @"Stage %s failed: %d", stageName, errorCode);
    
    unsigned int portTestResults = LiTestClientConnectivity(CONN_TEST_SERVER, 443, portTestFlags);

    dispatch_async(dispatch_get_main_queue(), ^{
        // Allow the display to go to sleep now
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        
        NSString* message = [NSString stringWithFormat:@"%s failed with error %d", stageName, errorCode];
        if (portTestFlags != 0) {
            char failingPorts[256];
            LiStringifyPortFlags(portTestFlags, "\n", failingPorts, sizeof(failingPorts));
            message = [message stringByAppendingString:[NSString stringWithFormat:@"\n\nCheck your firewall and port forwarding rules for port(s):\n%s", failingPorts]];
        }
        if (portTestResults != ML_TEST_RESULT_INCONCLUSIVE && portTestResults != 0) {
            message = [message stringByAppendingString:@"\n\nYour device's network connection is blocking Moonlight. Streaming may not work while connected to this network."];
        }
        
        UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Connection Failed"
                                                                       message:message
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [Utils addHelpOptionToDialog:alert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [self returnToMainFrame];
        }]];
        [self presentViewController:alert animated:YES completion:nil];
    });
    
    [_streamMan stopStream];
}

- (void) launchFailed:(NSString*)message {
    Log(LOG_I, @"Launch failed: %@", message);
    
    dispatch_async(dispatch_get_main_queue(), ^{
        // Allow the display to go to sleep now
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        
        UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Connection Error"
                                                                       message:message
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [Utils addHelpOptionToDialog:alert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [self returnToMainFrame];
        }]];
        [self presentViewController:alert animated:YES completion:nil];
    });
}

- (void)rumble:(unsigned short)controllerNumber lowFreqMotor:(unsigned short)lowFreqMotor highFreqMotor:(unsigned short)highFreqMotor {
    Log(LOG_I, @"Rumble on gamepad %d: %04x %04x", controllerNumber, lowFreqMotor, highFreqMotor);
    
    [_controllerSupport rumble:controllerNumber lowFreqMotor:lowFreqMotor highFreqMotor:highFreqMotor];
}

- (void) rumbleTriggers:(uint16_t)controllerNumber leftTrigger:(uint16_t)leftTrigger rightTrigger:(uint16_t)rightTrigger {
    Log(LOG_I, @"Trigger rumble on gamepad %d: %04x %04x", controllerNumber, leftTrigger, rightTrigger);
    
    [_controllerSupport rumbleTriggers:controllerNumber leftTrigger:leftTrigger rightTrigger:rightTrigger];
}

- (void) setMotionEventState:(uint16_t)controllerNumber motionType:(uint8_t)motionType reportRateHz:(uint16_t)reportRateHz {
    Log(LOG_I, @"Set motion state on gamepad %d: %02x %u Hz", controllerNumber, motionType, reportRateHz);
    
    [_controllerSupport setMotionEventState:controllerNumber motionType:motionType reportRateHz:reportRateHz];
}

- (void) setControllerLed:(uint16_t)controllerNumber r:(uint8_t)r g:(uint8_t)g b:(uint8_t)b {
    Log(LOG_I, @"Set controller LED on gamepad %d: l%02x%02x%02x", controllerNumber, r, g, b);
    
    [_controllerSupport setControllerLed:controllerNumber r:r g:g b:b];
}

- (void)connectionStatusUpdate:(int)status {
    Log(LOG_W, @"Connection status update: %d", status);

    // The stats overlay takes precedence over these warnings
    if (_statsUpdateTimer != nil) {
        return;
    }
    
    dispatch_async(dispatch_get_main_queue(), ^{
        switch (status) {
            case CONN_STATUS_OKAY:
                [self updateOverlayText:nil];
                break;
                
            case CONN_STATUS_POOR:
                if (self->_streamConfig.bitRate > 5000) {
                    [self updateOverlayText:@"Slow connection to PC\nReduce your bitrate"];
                }
                else {
                    [self updateOverlayText:@"Poor connection to PC"];
                }
                break;
        }
    });
}

- (void) updatePreferredDisplayMode:(BOOL)streamActive {
#if TARGET_OS_TV
    if (@available(tvOS 11.2, *)) {
        UIWindow* window = [[[UIApplication sharedApplication] delegate] window];
        AVDisplayManager* displayManager = [window avDisplayManager];
        
        // This logic comes from Kodi and MrMC
        if (streamActive) {
            int dynamicRange;
            
            if (LiGetCurrentHostDisplayHdrMode()) {
                dynamicRange = 2; // HDR10
            }
            else {
                dynamicRange = 0; // SDR
            }
            
            AVDisplayCriteria* displayCriteria = [[AVDisplayCriteria alloc] initWithRefreshRate:[_settings.framerate floatValue]
                                                                              videoDynamicRange:dynamicRange];
            displayManager.preferredDisplayCriteria = displayCriteria;
        }
        else {
            // Switch back to the default display mode
            displayManager.preferredDisplayCriteria = nil;
        }
    }
#endif
}

- (void) setHdrMode:(bool)enabled {
    Log(LOG_I, @"HDR is now: %s", enabled ? "active" : "inactive");
    dispatch_async(dispatch_get_main_queue(), ^{
        [self updatePreferredDisplayMode:YES];
    });
}

- (void) videoContentShown {
    [_spinner stopAnimating];
    [self.view setBackgroundColor:[UIColor blackColor]];

    // Also called when the picture comes back after a trip to another app: leave the pointer then
    if (_videoShown) {
        return;
    }
    _videoShown = YES;

    if (resuming && remoteScreen > 0) {
        [_streamView sendKeyCombo:@[@0xA2, @0xA4, @0xA0, @(0x70 + remoteScreen)]];
    }
    resuming = NO;

    // Start with the pointer in the middle of the streamed screen (the PC's main one by default):
    // absolute positions are relative to that screen, so a pointer left on another monitor comes back
    LiSendMousePositionEvent(self.streamConfig.width / 2, self.streamConfig.height / 2,
                             self.streamConfig.width, self.streamConfig.height);
}

- (void)didReceiveMemoryWarning
{
    [super didReceiveMemoryWarning];
    // Dispose of any resources that can be recreated.
}

- (void)gamepadPresenceChanged {
#if !TARGET_OS_TV
    if (@available(iOS 11.0, *)) {
        [self setNeedsUpdateOfHomeIndicatorAutoHidden];
    }
#endif
}

- (void)mousePresenceChanged {
#if !TARGET_OS_TV
    if (@available(iOS 14.0, *)) {
        [self setNeedsUpdateOfPrefersPointerLocked];
    }
#endif
}

- (void) streamExitRequested {
    Log(LOG_I, @"Gamepad combo requested stream exit");
    
    [self returnToMainFrame];
}

- (void)userInteractionBegan {
    // Disable hiding home bar when user is interacting.
    // iOS will force it to be shown anyway, but it will
    // also discard our edges deferring system gestures unless
    // we willingly give up home bar hiding preference.
    _userIsInteracting = YES;
#if !TARGET_OS_TV
    if (@available(iOS 11.0, *)) {
        [self setNeedsUpdateOfHomeIndicatorAutoHidden];
    }
#endif
}

- (void)userInteractionEnded {
    // Enable home bar hiding again if conditions allow
    _userIsInteracting = NO;
#if !TARGET_OS_TV
    if (@available(iOS 11.0, *)) {
        [self setNeedsUpdateOfHomeIndicatorAutoHidden];
    }
#endif
}

#if !TARGET_OS_TV
// Require a confirmation when streaming to activate a system gesture
- (UIRectEdge)preferredScreenEdgesDeferringSystemGestures {
    return UIRectEdgeAll;
}

- (BOOL)prefersHomeIndicatorAutoHidden {
    if ([_controllerSupport getConnectedGamepadCount] > 0 &&
        [_streamView getCurrentOscState] == OnScreenControlsLevelOff &&
        _userIsInteracting == NO) {
        // Autohide the home bar when a gamepad is connected
        // and the on-screen controls are disabled. We can't
        // do this all the time because any touch on the display
        // will cause the home indicator to reappear, and our
        // preferredScreenEdgesDeferringSystemGestures will also
        // be suppressed (leading to possible errant exits of the
        // stream).
        return YES;
    }
    
    return NO;
}

- (BOOL)shouldAutorotate {
    return YES;
}

- (BOOL)prefersPointerLocked {
    // Pointer lock breaks the UIKit mouse APIs, which is a problem because
    // GCMouse is horribly broken on iOS 14.0 for certain mice. Only lock
    // the cursor if there is a GCMouse present.
    return [GCMouse mice].count > 0;
}
#endif

@end
