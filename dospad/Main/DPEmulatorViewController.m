/*
 *  Copyright (C) 2010  Chaoji Li
 *
 *  DOSPAD is free software; you can redistribute it and/or modify
 *  it under the terms of the GNU General Public License as published by
 *  the Free Software Foundation; either version 2 of the License, or
 *  (at your option) any later version.
 *
 *  This program is distributed in the hope that it will be useful,
 *  but WITHOUT ANY WARRANTY; without even the implied warranty of
 *  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 *  GNU General Public License for more details.
 *
 *  You should have received a copy of the GNU General Public License
 *  along with this program; if not, write to the Free Software
 *  Foundation, Inc., 59 Temple Place - Suite 330, Boston, MA 02111-1307, USA.
 */

#import "DPEmulatorViewController.h"
#import "Common.h"
#import "AppDelegate.h"
#import "ColorTheme.h"
#import "DPTheme.h"
#import "DPGamepad.h"
#ifdef NDOS_X_HOST
#import "DPGamepadLayout.h"
#endif
#import "DPGamepadButtonEditor.h"
#import "DPThumbView.h"
#import "UIViewController+Alert.h"
#import "MfiGamepadManager.h"
#import "MfiGamepadMapperView.h"
#import "DPMouseManager.h"
#import "DPKeyboardManager.h"
#import "DPSettingsViewController.h"
#include <math.h>
#ifdef NDOS_X_HOST
#import "NDOSXMenu.h"
#import "NDOSXHost.h"
#endif

typedef NS_ENUM(NSInteger, DPFloatingInputType) {
	TAG_INPUT_MIN = 1000,
	TAG_INPUT_KEYBOARD,
	TAG_INPUT_MOUSE_BUTTONS,
	TAG_INPUT_GAMEPAD,
	TAG_INPUT_JOYSTICK,
	TAG_INPUT_NUMPAD,
	TAG_INPUT_PIANO_KEYBOARD,
	TAG_INPUT_MAX
};

static struct {
    int type;
    NSString *symbol;
    NSString *label;
} toggleButtonInfo [] = {
    {TAG_INPUT_KEYBOARD, @"keyboard", @"Keyboard"},
    {TAG_INPUT_MOUSE_BUTTONS, @"computermouse", @"Mouse buttons"},
    {TAG_INPUT_GAMEPAD, @"gamecontroller", @"Gamepad"},
    {TAG_INPUT_JOYSTICK, @"l.joystick", @"Joystick"},
    {TAG_INPUT_NUMPAD, @"number.square", @"Number pad"},
    {TAG_INPUT_PIANO_KEYBOARD, @"pianokeys", @"Piano keyboard"},
};
#define NUM_BUTTON_INFO (sizeof(toggleButtonInfo)/sizeof(toggleButtonInfo[0]))

static BOOL IsUsableLayoutSize(CGSize size)
{
    return isfinite(size.width) && isfinite(size.height) && size.width > 0 && size.height > 0;
}

static CGRect FloatingControlFrame(CGPoint origin, CGSize preferredSize, CGRect bounds)
{
    CGSize size = CGSizeMake(MIN(preferredSize.width, bounds.size.width),
                             MIN(preferredSize.height, bounds.size.height));
    CGFloat x = MAX(CGRectGetMinX(bounds), MIN(origin.x, CGRectGetMaxX(bounds) - size.width));
    CGFloat y = MAX(CGRectGetMinY(bounds), MIN(origin.y, CGRectGetMaxY(bounds) - size.height));
    return (CGRect){CGPointMake(x, y), size};
}

@interface DPEmulatorSceneView : UIImageView
@property (nonatomic, weak) UIView *screenView;
@end

@implementation DPEmulatorSceneView
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event
{
    // The guest can extend below the scene while controls stay inside the safe area.
    if (point.y >= CGRectGetMaxY(self.bounds) && !self.hidden && self.userInteractionEnabled && self.alpha > 0.01) {
        UIView *screen = self.screenView;
        if (screen.superview == self) {
            return [screen hitTest:[self convertPoint:point toView:screen] withEvent:event];
        }
    }
    return [super hitTest:point withEvent:event];
}
@end

@interface DPEmulatorViewController ()
<
	SDL_uikitopenglview_delegate,
	MouseHoldDelegate,
	KeyDelegate,
	UIAlertViewDelegate,
	DOSPadEmulatorDelegate,
	UIDocumentPickerDelegate,
	DPGamepadDelegate,
    DPMouseManagerDelegate,
    DPKeyboardManagerDelegate,
	MfiGamepadManagerDelegate,
	MfiGamepadMapperDelegate,
    UIPencilInteractionDelegate,
    UIAdaptivePresentationControllerDelegate
>
{
	MfiGamepadConfiguration *_mfiConfig;
	MfiGamepadManager *_mfiManager;
	MfiGamepadMapperView *_mfiMapper;

	// Only used in portrait mode
	UIView *_rootContainer;
	DPTheme *_currentTheme;
#ifdef NDOS_X_HOST
    DPTheme *_controlsTheme;
#endif
	DPThemeScene *_currentScene;
	
    UILabel *labCycles;
    UILabel *labCycles2;
    FrameskipIndicator *fsIndicator;
    UILabel *labFrameskip2;
	
    FloatPanel *fullscreenPanel;
    BOOL _toolbarCollapsed;
    NSMutableDictionary<NSString *, UIButton *> *_toolbarButtons;
    UIView *_toolbarReadout;
    UIDocumentPickerViewController *_guardedImageMountPicker;
    
#ifdef NDOS_X_HOST
    DPSettingsViewController *_settingsSheet;
    NDOSXMenuViewController *_engineMenu;
    BOOL _landscapeKeyboardWasVisible;
#endif
    BOOL _settingsPresented;
    BOOL _emulatorVisible;
    BOOL shouldShrinkScreen;
    CGRect _screenRect; // portraint only?
    
    HoldIndicator *holdIndicator;
    KeyboardView *kbd;
    KeyboardView *numpad;
    PianoKeyboard *piano;
}

@property (strong) DPGamepadConfiguration *gamepadConfig;
@end

@implementation DPEmulatorViewController

//MARK: - View Controller Support
- (void)dealloc
{
	[[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (UILabel*)cyclesLabel:(CGRect)frame
{
	if (labCycles) {
		labCycles.frame = frame;
		return labCycles;
	}
    labCycles = [[UILabel alloc] initWithFrame:frame];
    labCycles.backgroundColor = [UIColor clearColor];
    labCycles.textColor=[UIColor colorWithRed:74/255.0 green:1 blue:55/255.0 alpha:1];
    labCycles.font=[UIFont fontWithName:@"DBLCDTempBlack" size:frame.size.height*.6];
    labCycles.text=[self currentCycles];
    labCycles.textAlignment = NSTextAlignmentCenter;
    //labCycles.baselineAdjustment=UIBaselineAdjustmentAlignCenters;
    return labCycles;
}

- (UIView*)findInputView:(NSInteger)tag
{
	for (UIView *v in _rootContainer.subviews)
	{
        if (v.tag == tag && !v.hidden)
            return v;
	}
	return nil;
}

- (void)toggleInput:(id)sender
{
    UIButton *btn = (UIButton*)sender;
    
    if ([self removeFloatingInput:btn.tag] == NO) {
		[self createFloatingInput:btn.tag];
	}
}

- (BOOL)usesRoomyLandscapeLayoutForSize:(CGSize)size
{
#ifdef NDOS_X_HOST
    return size.width >= 700 && size.height >= 500;
#else
    return UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad;
#endif
}

- (CGFloat)floatingKeyboardHeightForSize:(CGSize)size
{
    CGFloat preferredHeight = [self usesRoomyLandscapeLayoutForSize:size] ? 250 : 175;
    return MIN(preferredHeight, size.height);
}

// Return YES if floating input of type is on the screen
- (BOOL)removeFloatingInput:(DPFloatingInputType)type
{
    UIView *v = [self findInputView:type];
    if (v) {
#ifdef NDOS_X_HOST
        if (_currentScene.isPortrait && [v isKindOfClass:DPGamepad.class]) {
            v.hidden=YES;
            [self findKeyboard].hidden=NO;
        } else
#endif
        [v removeFromSuperview];
	    [self refreshFullscreenPanel];
        
        // Shrink screen when keyboard is enabled
        if ([DPSettings shared].autoShrinkScreenKeyboardEnabled && type == TAG_INPUT_KEYBOARD &&
            [self usesRoomyLandscapeLayoutForSize:_rootContainer.bounds.size] && !_currentScene.isPortrait && shouldShrinkScreen)
        {
            [self toggleScreenSize];
        }
        
    	return YES;
	}
	return NO;
}

- (void)createFloatingInput:(DPFloatingInputType)type
{
#ifdef NDOS_X_HOST
    if (type==TAG_INPUT_JOYSTICK && ![self checkJoystickAvailable]) return;
    if (_currentScene.isPortrait && (type==TAG_INPUT_GAMEPAD || type==TAG_INPUT_JOYSTICK)) {
        _landscapeKeyboardWasVisible = NO;
        [self showGamepadForInput:type];
        return;
    }
#endif
    // Remove currently active controls as new control is toggled
    // Not triggered when control is manually removed from screen via panel button
	for (UIView* v in _rootContainer.subviews)
	{
        if (v.tag > TAG_INPUT_MIN && v.tag < TAG_INPUT_MAX) {
            if(![DPSettings shared].mouseNumpadMultiToggle ||
               (type == TAG_INPUT_GAMEPAD || type == TAG_INPUT_KEYBOARD || type == TAG_INPUT_JOYSTICK || type == TAG_INPUT_PIANO_KEYBOARD) ||
               ([DPSettings shared].mouseNumpadMultiToggle && (type == TAG_INPUT_MOUSE_BUTTONS && v.tag != TAG_INPUT_NUMPAD)) ||
               ([DPSettings shared].mouseNumpadMultiToggle && (type == TAG_INPUT_NUMPAD && v.tag != TAG_INPUT_MOUSE_BUTTONS))) {
                [v removeFromSuperview];
            }
        }
        
        //Deprecated
        //UILabel *mouseButtons = (UILabel *)[_rootContainer viewWithTag:TAG_INPUT_MOUSE_BUTTONS];
        //UILabel *numpadButtons = (UILabel *)[self.view viewWithTag:TAG_INPUT_NUMPAD];
        //if (v.tag > TAG_INPUT_MIN && v.tag < TAG_INPUT_MAX) {
        //    v.hidden = true;
        //}
	}
	
	switch (type) {
        case TAG_INPUT_NUMPAD:
            [self createNumpadAt:CGPointMake(CGRectGetMaxX(_rootContainer.bounds) - 160, 250) animated:YES];
            break;
        case TAG_INPUT_KEYBOARD:
            [self createPCKeyboard];
            break;
        case TAG_INPUT_PIANO_KEYBOARD:
            [self createPianoKeyboard];
            break;
        case TAG_INPUT_GAMEPAD:
            [self createGamepad];
            break;
        case TAG_INPUT_JOYSTICK:
            [self createJoystick];
            break;
        case TAG_INPUT_MOUSE_BUTTONS:
            [self createMouseButtonsAt:CGPointMake(0, 410) animated:YES];
            break;
        default:
            break;
	}

    [self refreshFullscreenPanel];
}


- (BOOL)allowsInput:(DPFloatingInputType)type
{
#ifdef NDOS_X_HOST
    if (type==TAG_INPUT_GAMEPAD || type==TAG_INPUT_JOYSTICK) return YES;
#endif
	switch (type) {
		case TAG_INPUT_JOYSTICK:
			return DEFS_GET_BOOL(kJoystickEnabled);
		case TAG_INPUT_NUMPAD:
			return DEFS_GET_BOOL(kNumpadEnabled);
		case TAG_INPUT_PIANO_KEYBOARD:
			return NO;
		default:
			return YES;
	}
}

- (UIButton *)toolbarButton:(NSString *)symbol label:(NSString *)label action:(SEL)action
{
    NSString *key = [NSString stringWithFormat:@"%@/%@", symbol, NSStringFromSelector(action)];
    UIButton *button = _toolbarButtons[key];
    if (button) return button;
    button = [UIButton buttonWithType:UIButtonTypeSystem];
    _toolbarButtons[key] = button;
    button.frame = CGRectMake(0, 0, 44, 44);
    [button setImage:[UIImage systemImageNamed:symbol withConfiguration:
        [UIImageSymbolConfiguration configurationWithPointSize:23 weight:UIImageSymbolWeightRegular]]
           forState:UIControlStateNormal];
    button.tintColor = UIColor.lightGrayColor;
    button.accessibilityLabel = label;
    button.layer.shadowColor = UIColor.blackColor.CGColor;
    button.layer.shadowOpacity = 0.65;
    button.layer.shadowRadius = 1.5;
    button.layer.shadowOffset = CGSizeMake(0, 1);
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}

- (void)refreshFullscreenPanel
{
    if (!fullscreenPanel) return;
    NSMutableArray *items = [NSMutableArray array];
    [items addObject:[self toolbarButton:@"arrow.up.left.and.arrow.down.right" label:@"Toggle screen size" action:@selector(toggleScreenSize)]];

    if (!_toolbarReadout) {
        UIView *readout = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 90, 44)];
        labCycles2 = [[UILabel alloc] initWithFrame:CGRectMake(0, 2, 90, 23)];
        labCycles2.font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightMedium];
        labCycles2.text = [self currentCycles];
        labFrameskip2 = [[UILabel alloc] initWithFrame:CGRectMake(0, 25, 90, 17)];
        labFrameskip2.font = [UIFont systemFontOfSize:10];
        labFrameskip2.text = [NSString stringWithFormat:@"FS %d", [self currentFrameskip]];
        for (UILabel *label in @[labCycles2, labFrameskip2]) {
            label.textColor = UIColor.lightGrayColor;
            label.textAlignment = NSTextAlignmentCenter;
            label.adjustsFontSizeToFitWidth = YES;
            label.layer.shadowColor = UIColor.blackColor.CGColor;
            label.layer.shadowOpacity = 0.65;
            label.layer.shadowRadius = 1.5;
            label.layer.shadowOffset = CGSizeMake(0, 1);
            [readout addSubview:label];
        }
        labCycles2.accessibilityLabel = @"CPU cycles";
        labFrameskip2.accessibilityLabel = @"Frameskip";
        labCycles2.accessibilityValue = labCycles2.text;
        labFrameskip2.accessibilityValue = labFrameskip2.text;
        _toolbarReadout = readout;
    }
    [items addObject:_toolbarReadout];

    for (int i = 0; i < NUM_BUTTON_INFO; i++) {
        if ([self allowsInput:toggleButtonInfo[i].type]) {
            UIButton *button = [self toolbarButton:toggleButtonInfo[i].symbol label:toggleButtonInfo[i].label action:@selector(toggleInput:)];
            BOOL active = [self findInputView:toggleButtonInfo[i].type] != nil;
            button.tintColor = active ? self.view.tintColor : UIColor.lightGrayColor;
            if (active) button.accessibilityTraits |= UIAccessibilityTraitSelected;
            else button.accessibilityTraits &= ~UIAccessibilityTraitSelected;
            button.tag = toggleButtonInfo[i].type;
            [items addObject:button];
        }
    }
#ifndef NDOS_X_HOST
    [items addObject:[self toolbarButton:@"opticaldisc" label:@"Open disk image" action:@selector(openImageMount:)]];
#endif
#ifdef NDOS_X_HOST
    [items addObject:[self toolbarButton:@"list.bullet" label:@"Engine Menu" action:@selector(showEngineMenu:)]];
#endif
    [items addObject:[self toolbarButton:@"gearshape" label:@"Settings" action:@selector(showOption:)]];
#ifndef NDOS_X_HOST
    [items addObject:[self toolbarButton:@"gamecontroller" label:@"Controller mapping" action:@selector(openMfiMapper:)]];
#endif
    [fullscreenPanel setItems:items];
}

-(void)updateFrameskip:(NSNumber*)skip
{
    fsIndicator.count=[skip intValue];
    labFrameskip2.text = [NSString stringWithFormat:@"FS %d", skip.intValue];
    labFrameskip2.accessibilityValue = labFrameskip2.text;
    if (_currentScene && !_currentScene.isPortrait)
    {
        [fullscreenPanel showContent];
    }
}

-(void)updateCpuCycles:(NSString*)title
{
    labCycles.text=title;
    labCycles2.text=title;
    labCycles2.accessibilityValue = title;
    if (_currentScene && !_currentScene.isPortrait)
    {
        [fullscreenPanel showContent];    
    }
}


-(void)updateAlpha
{
    float a = [DPSettings shared].floatAlpha;
    for (UIView *v in _rootContainer.subviews)
    {
    	if (v.tag > TAG_INPUT_MIN && v.tag < TAG_INPUT_MAX)
    	{
    		v.alpha = a;
		}
	}
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    
    [[DOSPadEmulator sharedInstance] setDelegate:self];
    
    self.screenView.delegate=self;
    self.screenView.mouseHoldDelegate=self;

    holdIndicator = [[HoldIndicator alloc] initWithFrame:CGRectMake(0,0,100,100)];
    holdIndicator.alpha = 0;
    //holdIndicator.transform = CGAffineTransformMakeScale(1.5, 1.5);
    [self.view addSubview:holdIndicator];
    
    NSURL *url = [[NSBundle mainBundle].resourceURL URLByAppendingPathComponent:@"default.idostheme"];
    _currentTheme = [[DPTheme alloc] initWithURL:url];
#ifdef NDOS_X_HOST
    _controlsTheme=[[DPTheme alloc] initWithURL:[NSBundle.mainBundle.resourceURL
        URLByAppendingPathComponent:@"ndos-x-controls.idostheme"]];
#endif
    self.view.backgroundColor = _currentTheme.backgroundColor;

#ifdef APPSTORE
    // For non appstore builds, we should use private API to support
    // external keyboard.
    // For iOS 14+, we use GCKeyboard - https://developer.apple.com/documentation/gamecontroller/gckeyboard
    // Otherwise use KeyboardSpy which is a hack.
    if (@available(iOS 14.0, *)) {
        NSLog(@"GCKeyboard Selected");
    } else {
        self.kbdspy = [[KeyboardSpy alloc] initWithFrame:CGRectMake(0,0,60,40)];
        [self.view addSubview:self.kbdspy];
    }
#endif
    
    // Pencil 2 gesture support
    if (@available(iOS 12.1, *)) {
        UIPencilInteraction *pencilInteraction = [[UIPencilInteraction alloc] init];
        pencilInteraction.delegate = self;
        [self.view addInteraction:pencilInteraction];
    }

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(didSettingsChanged:) name:DPFSettingsChangedNotification object:nil];
}

-(void)updateScreen
{
    CGRect viewRect = _rootContainer.bounds;
    if (_currentScene.isPortrait)
    {
        [self fillScreen:_screenRect];
    }
    else
    {
        //MARK: Screen shrink
        if (shouldShrinkScreen)
        {
            if ([self usesRoomyLandscapeLayoutForSize:viewRect.size]) {
                viewRect.size.height -= [self floatingKeyboardHeightForSize:viewRect.size];
                [self putScreen:viewRect scaleMode:[DPSettings shared].screenScaleMode];
            } else {
                [self putScreen:viewRect scaleMode:DPScreenScaleModeAspectFit4x3];
            }
        }
        else
        {
            DPScreenScaleMode scaleMode = [DPSettings shared].screenScaleMode;
            if (scaleMode == DPScreenScaleModeFill) {
                CGRect bounds = self.view.bounds;
                CGRect safe = _rootContainer.frame;
                CGFloat topInset = CGRectGetMinY(safe) - CGRectGetMinY(bounds);
                CGFloat bottomInset = CGRectGetMaxY(bounds) - CGRectGetMaxY(safe);
                CGFloat margin = MAX(topInset, bottomInset);
                UIScreen *display = self.view.window.windowScene.screen;
                CGSize displaySize = display.bounds.size;
                if (CGSizeEqualToSize(display.nativeBounds.size, CGSizeMake(1668, 2420)) &&
                    CGRectGetWidth(safe) == CGRectGetWidth(bounds) &&
                    CGRectGetWidth(bounds) == MAX(displaySize.width, displaySize.height) &&
                    CGRectGetHeight(bounds) == MIN(displaySize.width, displaySize.height)) {
                    // The 11-inch iPad display mask needs 38 points at the full-width corners.
                    margin = MAX(margin, 38);
                }
                CGFloat height = CGRectGetHeight(bounds) - 2 * margin;
                if (height > 0) {
                    viewRect.origin.y += margin - topInset;
                    viewRect.size.height = height;
                }
            } else if (scaleMode == DPScreenScaleModeFillToBottom) {
                viewRect.size.height += MAX(0, CGRectGetMaxY(self.view.bounds) - CGRectGetMaxY(_rootContainer.frame));
            }
            [self putScreen:viewRect scaleMode:scaleMode];
        }
    }
}

- (void)toggleScreenSize
{
    shouldShrinkScreen = !shouldShrinkScreen;
    [self updateScreen];
}

// iPhone have many different sizes, but only 3 aspect ratios:
// - 4:3   Original up to iPhone 4S
// - 16:9  iPhone 5 & 6
// - 20:9  iPhone X
- (DPThemeScene*)findSceneForSize:(CGSize)size
{
    CGFloat aspectRatio = size.width / size.height;
    
    if (size.width < size.height)
    {
        if (aspectRatio < 0.52)
        {
            // iPhone Max
            return [_currentTheme findSceneByName:@"iphone-portrait-tall"];
        }
        else if (aspectRatio < 0.6)
        {
            // iPhone 5,6
            return [_currentTheme findSceneByName:@"iphone-portrait-medium"];
        }
        else
        {
            if (size.width >= 768) {
                return [_currentTheme findSceneByName:@"ipad-portrait"];
            } else {
                // iPhone 4S
                return [_currentTheme findSceneByName:@"iphone-portrait-small"];
            }
        }
    }
    else
    {
        if ([self usesRoomyLandscapeLayoutForSize:size]) {
            return [_currentTheme findSceneByName:@"ipad-landscape"];
        }
        if (size.width <= 480) { // iPhone 4S
            return [_currentTheme findSceneByName:@"iphone-landscape-short"];
        } else if (aspectRatio < 1.5) {
            return [_currentTheme findSceneByName:@"iphone-landscape-short"];
        } else if (aspectRatio < 1.92 ) {
            return [_currentTheme findSceneByName:@"iphone-landscape-medium"];
        } else {
            return [_currentTheme findSceneByName:@"iphone-landscape-long"];
        }
    }
}

- (UIView*)createSceneView:(DPThemeScene*)scene frame:(CGRect)rootRect
{
    CGFloat scaleX = rootRect.size.width / scene.size.width;
    CGFloat scaleY = rootRect.size.height / scene.size.height;

    DPEmulatorSceneView *sceneContainer = [[DPEmulatorSceneView alloc] initWithFrame:rootRect];
    sceneContainer.userInteractionEnabled = YES;
    if (scene.backgroundImageURL) {
        sceneContainer.image = [UIImage imageWithContentsOfFile:scene.backgroundImageURL.path];
    }
    
    for (NSDictionary *x in scene.nodes)
    {
        CGRect frame = CGRectZero;
        if (x[@"frame"]) {
            NSArray *t = x[@"frame"];
            frame.origin.x    = [t[0] floatValue] * scaleX;
            frame.origin.y    = [t[1] floatValue] * scaleY;
            frame.size.width  = [t[2] floatValue] * scaleX;
            frame.size.height = [t[3] floatValue] * scaleY;
        }
        NSString *type = x[@"type"];
        BOOL hidden = [x[@"hidden"] boolValue];
        if ([type isEqualToString:@"screen"])
        {
            [sceneContainer addSubview:self.screenView];
            sceneContainer.screenView = self.screenView;
            _screenRect = frame;
        }
        else if ([type isEqualToString:@"cycles-label"])
        {
            [sceneContainer addSubview:[self cyclesLabel:frame]];
        }
        else if ([type isEqualToString:@"keyboard"])
        {
            KeyboardView* kv;
            kv = [[KeyboardView alloc] initWithFrame:frame layout:x[@"layout"]];
            kv.hidden = hidden;
            [sceneContainer addSubview:kv];
        }
        else if ([type isEqualToString:@"gamepad"])
        {
            NSString *sceneName = x[@"scene"];
            if (!sceneName) sceneName = @"gamepad";
            DPThemeScene *scn = [
#ifdef NDOS_X_HOST
                _controlsTheme
#else
                _currentTheme
#endif
                findSceneByName:sceneName];
            DPGamepad *gamepad = [[DPGamepad alloc] initWithFrame:frame scene:scn];
            gamepad.gamepadDelegate = self;
            gamepad.hidden = hidden;
#ifdef NDOS_X_HOST
            gamepad.tag=TAG_INPUT_GAMEPAD;
#endif
            if (_gamepadConfig) {
                [gamepad applyConfiguration:_gamepadConfig];
            }
            [sceneContainer addSubview:gamepad];
        }
        else if ([type isEqualToString:@"landbar"])
        {
            frame = [self landscapeToolbarFrame:rootRect];

            fullscreenPanel = [[FloatPanel alloc] initWithFrame:frame];
            _toolbarButtons = [NSMutableDictionary dictionary];
            _toolbarReadout = nil;
            __weak DPEmulatorViewController *weakSelf = self;
            fullscreenPanel.visibilityChanged = ^(BOOL collapsed) {
                DPEmulatorViewController *controller = weakSelf;
                if (controller) controller->_toolbarCollapsed = collapsed;
            };
            [fullscreenPanel applyAutoHideDelay:[DPSettings shared].toolbarAutoHideDelay];
            [sceneContainer addSubview:fullscreenPanel];
            [self refreshFullscreenPanel];
            [fullscreenPanel setCollapsed:_toolbarCollapsed animated:NO];
        }
        else if ([type isEqualToString:@"image"])
        {
            UIImageView *iv = [[UIImageView alloc] initWithFrame:frame];
            if (x[@"bgcolor"]) {
                iv.backgroundColor = [UIColor hexColor:x[@"bgcolor"]];
            }
            if (x[@"bg"]) {
                iv.image = [scene getImage:x[@"bg"]];
            }
            [sceneContainer addSubview:iv];
        }
        else if ([type isEqualToString:@"button"])
        {
#ifdef NDOS_X_HOST
            // Compact portrait scenes have a single gamepad slot and no floppy slot.
            if (scene.isPortrait && [x[@"id"] isEqual:@"gamepad-toggle"] &&
                ![[scene.nodes valueForKey:@"id"] containsObject:@"floppy"]) {
                CGRect pickerFrame;
                CGRect menuFrame;
                CGRectDivide(frame, &pickerFrame, &menuFrame, CGRectGetWidth(frame) / 2, CGRectMinXEdge);
                UIButton *picker = [[UIButton alloc] initWithFrame:pickerFrame];
                [self registerButton:picker name:@"floppy"];
                [sceneContainer addSubview:picker];
                frame = menuFrame;
            }
#endif
            UIButton *btn = [[UIButton alloc] initWithFrame:frame];
            [btn setImage:[scene getImage:x[@"bg"]]
                forState:UIControlStateNormal];
            [btn setImage:[scene getImage:x[@"bg-pressed"]]
                forState:UIControlStateHighlighted];
            [self registerButton:btn name:x[@"id"]];
            [sceneContainer addSubview:btn];
        }
    }
    return sceneContainer;

}

- (void)viewWillLayoutSubviews
{
    CGRect viewRect = [self safeRootRect];
    //CGRect viewRect = CGRectMake(0,0,480,320);
    [super viewWillLayoutSubviews];
    if (!IsUsableLayoutSize(viewRect.size)) return;
    DPThemeScene *scene = [self findSceneForSize:viewRect.size];
    NSAssert(scene != nil, @"No scene for %@", @(viewRect));
    if (_currentScene == scene && _rootContainer &&
        CGRectEqualToRect(_rootContainer.frame, viewRect))
    {
        // No change
        return;
    }
#ifdef NDOS_X_HOST
    DPGamepad *gamepad = [self findGamepad];
    [gamepad.controlLayout cancel];
    BOOL sameOrientation = scene.isPortrait == _currentScene.isPortrait;
    NSInteger gamepadMode = sameOrientation && gamepad && !gamepad.hidden ? gamepad.tag : TAG_INPUT_MIN;
    UIView *mouseButtons = [self findInputView:TAG_INPUT_MOUSE_BUTTONS];
    UIView *numberPad = [self findInputView:TAG_INPUT_NUMPAD];
    if (_rootContainer && !_currentScene.isPortrait)
        _landscapeKeyboardWasVisible = [self findInputView:TAG_INPUT_KEYBOARD] != nil;
#endif
    if (_rootContainer) {
        NSLog(@"Recreate scene %@ %@, origin=%@", scene.name, @(viewRect), @(_rootContainer.bounds));
        [fullscreenPanel removeFromSuperview];
        fullscreenPanel = nil;
#ifdef NDOS_X_HOST
        [self releaseTouchControls];
        [self.screenView cancelEmulatorTouches];
#endif
        [_rootContainer removeFromSuperview];
    }
    _currentScene=scene;
    _rootContainer = [self createSceneView:_currentScene frame:viewRect];
    [self.view addSubview:_rootContainer];
#ifdef NDOS_X_HOST
    if (_currentScene.isPortrait) [self configurePlacement:[self findGamepad]];
    if (gamepadMode == TAG_INPUT_GAMEPAD || gamepadMode == TAG_INPUT_JOYSTICK) {
        [self showGamepadForInput:gamepadMode];
    } else if (fullscreenPanel) {
        if (_landscapeKeyboardWasVisible) [self createPCKeyboard];
        if (mouseButtons) [self createMouseButtonsAt:mouseButtons.frame.origin animated:NO];
        if (numberPad) [self createNumpadAt:numberPad.frame.origin animated:NO];
    }
    [self refreshFullscreenPanel];
#endif
    [self updateScreen];
}

- (void)registerButton:(UIButton*)btn name:(NSString*)name
{
#ifdef NDOS_X_HOST
    // Keep Engine Menu in its established location and provide separate touch controls.
    if ([name isEqualToString:@"gamepad-toggle"]) {
        [btn setImage:[UIImage systemImageNamed:@"list.bullet"] forState:UIControlStateNormal];
        [btn setImage:nil forState:UIControlStateHighlighted];
        btn.tintColor=UIColor.lightGrayColor;btn.accessibilityLabel=@"Engine Menu";
        [btn addTarget:self action:@selector(showEngineMenu:) forControlEvents:UIControlEventTouchUpInside];
        return;
    }
    if ([name isEqualToString:@"floppy"]) {
        [btn setImage:[UIImage systemImageNamed:@"gamecontroller"] forState:UIControlStateNormal];
        [btn setImage:nil forState:UIControlStateHighlighted];
        btn.tintColor=UIColor.lightGrayColor;btn.accessibilityLabel=@"Touch controls";
        [btn addTarget:self action:@selector(showTouchControls:) forControlEvents:UIControlEventTouchUpInside];
        return;
    }
    if ([name isEqualToString:@"cdrom"]) {btn.enabled=NO;return;}
#endif
    if ([name isEqualToString:@"power"])
    {
        btn.accessibilityLabel = NSLocalizedString(@"Settings", nil);
        [btn addTarget:self action:@selector(showOption:) forControlEvents:UIControlEventTouchUpInside];
    }
    else if ([name isEqualToString:@"gamepad-toggle"])
    {
        [btn addTarget:self action:@selector(toggleGamepad:) forControlEvents:UIControlEventTouchUpInside];
    }
    else if ([name isEqualToString:@"floppy"])
    {
        [btn addTarget:self action:@selector(mountDrive:) forControlEvents:UIControlEventTouchUpInside];
    }
    else if ([name isEqualToString:@"cdrom"])
    {
        [btn addTarget:self action:@selector(mountCDDrive:) forControlEvents:UIControlEventTouchUpInside];
    }
    else if ([name isEqualToString:@"mouse-right"])
    {
        [btn addTarget:self
                         action:@selector(onMouseRightDown)
               forControlEvents:UIControlEventTouchDown];
        [btn addTarget:self
                        action:@selector(onMouseRightUp)
              forControlEvents:UIControlEventTouchUpInside];
    }
    else if ([name isEqualToString:@"mouse-left"])
    {
        [btn addTarget:self
                    action:@selector(onMouseLeftDown)
          forControlEvents:UIControlEventTouchDown];
        [btn addTarget:self
                    action:@selector(onMouseLeftUp)
          forControlEvents:UIControlEventTouchUpInside];
    }
}

- (CGRect)landscapeToolbarFrame:(CGRect)bounds
{
    CGFloat maximumWidth = [self usesRoomyLandscapeLayoutForSize:bounds.size] ? 700 : 480;
    CGFloat width = MIN(maximumWidth, bounds.size.width);
    CGFloat y = [DPSettings shared].landbarToggleBottomScreen ? MAX(0, bounds.size.height - 44) : 0;
    return CGRectMake((bounds.size.width - width) / 2, y, width, 44);
}

- (void)didSettingsChanged:(NSNotification *)note
{
    NSSet *keys = note.userInfo[@"keys"];
    if ([keys containsObject:@"toolbar_auto_hide_delay"])
        [fullscreenPanel applyAutoHideDelay:[DPSettings shared].toolbarAutoHideDelay];
    if ([keys containsObject:@"screen_scale_mode"] || [keys containsObject:@"screen_landscape_size"] ||
        [keys containsObject:@"screen_pixelated"])
        [self updateScreen];
    if ([keys containsObject:@"transparency"]) [self updateAlpha];
    if ([keys containsObject:@"landbar_toggle_bottom_screen"] && fullscreenPanel.superview) {
        fullscreenPanel.frame = [self landscapeToolbarFrame:fullscreenPanel.superview.bounds];
#ifdef NDOS_X_HOST
        [[self findGamepad].controlLayout reloadPositions];
#endif
    }
    if ([keys containsObject:kNumpadEnabled] || [keys containsObject:kJoystickEnabled]) {
        if (![self allowsInput:TAG_INPUT_NUMPAD]) [self removeFloatingInput:TAG_INPUT_NUMPAD];
        if (![self allowsInput:TAG_INPUT_JOYSTICK]) [self removeFloatingInput:TAG_INPUT_JOYSTICK];
        [self refreshFullscreenPanel];
    }
    if ([keys containsObject:@"show_mouse_hold"] && ![DPSettings shared].showMouseHold)
        holdIndicator.alpha = 0;
    if ([keys containsObject:@"auto_shrink_screen_keyboard_enabled"] && [self usesRoomyLandscapeLayoutForSize:_rootContainer.bounds.size] &&
        !_currentScene.isPortrait && [self findInputView:TAG_INPUT_KEYBOARD]) {
        BOOL shrink = [DPSettings shared].autoShrinkScreenKeyboardEnabled;
        if (shrink != shouldShrinkScreen) [self toggleScreenSize];
    }
    if ([keys containsObject:@"mouse_numpad_multi_toggle"] && ![DPSettings shared].mouseNumpadMultiToggle &&
        [self findInputView:TAG_INPUT_NUMPAD] && [self findInputView:TAG_INPUT_MOUSE_BUTTONS])
        [self removeFloatingInput:TAG_INPUT_MOUSE_BUTTONS];
}

//MARK: - Pencil Delegates/Control
- (void)pencilInteractionDidTap:(UIPencilInteraction *)interaction API_AVAILABLE(ios(12.1)){
#ifdef NDOS_X_HOST
    return;
#endif
    if (dospad_settings_open()) return;
    //NSLog(@"Pencil double tap gesture detected");
    [self.screenView sendMouseEvent:0 left:NO down:YES];
    [self.screenView sendMouseEvent:0 left:NO down:NO];
}

//MARK: - Numpad Controls
- (void)showFloatingControl:(UIView *)control atFrame:(CGRect)frame animated:(BOOL)animated
{
    control.alpha = [DPSettings shared].floatAlpha;
    control.frame = animated ? CGRectOffset(frame, 0, frame.size.height) : frame;
    [_rootContainer addSubview:control];
    if (animated) [UIView animateWithDuration:0.3 animations:^{ control.frame = frame; }];
}

- (void)createNumpadAt:(CGPoint)origin animated:(BOOL)animated
{
    CGRect frame = FloatingControlFrame(origin, CGSizeMake(160, 200), _rootContainer.bounds);
    KeyboardView *numberPad = [[KeyboardView alloc] initWithFrame:frame layout:@"kpad4x5"];
    numberPad.tag = TAG_INPUT_NUMPAD;
    [self showFloatingControl:numberPad atFrame:frame animated:animated];
}

//MARK: - Keyboard Controls
- (void)createPCKeyboard
{
	const CGFloat keyboardHeight = [self floatingKeyboardHeightForSize:_rootContainer.bounds.size];
	CGRect rect = CGRectMake(0,
		_rootContainer.bounds.size.height-keyboardHeight,
		_rootContainer.bounds.size.width,
		keyboardHeight);
	kbd = [[KeyboardView alloc] initWithFrame:rect
			layout:(NSString*)[_currentScene getAttribute:@"keyboard"]];
	kbd.alpha = [DPSettings shared].floatAlpha;
	[_rootContainer addSubview:kbd];
	kbd.tag = TAG_INPUT_KEYBOARD;
    
    // Shrink screen when keyboard is enabled
    if ([DPSettings shared].autoShrinkScreenKeyboardEnabled && [self usesRoomyLandscapeLayoutForSize:_rootContainer.bounds.size] &&
        !_currentScene.isPortrait && !shouldShrinkScreen)
    {
        [self toggleScreenSize];
    }
}

// Portrait mode only
- (KeyboardView*)findKeyboard
{
    for (UIView *v in _rootContainer.subviews) {
        if ([v isKindOfClass:KeyboardView.class])
            return (KeyboardView*)v;
    }
    return nil;
}

// MARK: GCKeyboard Manager

- (void)keyboardManager:(DPKeyboardManager *)manager scancode:(int)scancode pressed:(BOOL)pressed
{
    if (dospad_settings_open()) return;
    SDL_SendKeyboardKey( 0, pressed?SDL_PRESSED:SDL_RELEASED, scancode);
}


//MARK: - Gamepad Controls/Delegates
- (void)createGamepad
{
    DPGamepad *gamepad = [self createGamepadHelper];
    gamepad.alpha = [DPSettings shared].floatAlpha;
    gamepad.tag = TAG_INPUT_GAMEPAD;
}

- (DPGamepad*)createGamepadHelper
{
    DPThemeScene *scn = [
#ifdef NDOS_X_HOST
        _controlsTheme
#else
        _currentTheme
#endif
        findSceneByName:(NSString*)[_currentScene getAttribute:@"gamepad"]];
	CGSize size = _rootContainer.bounds.size;
	CGFloat preferredHeight = [self usesRoomyLandscapeLayoutForSize:size] ? size.width * 0.3 : 240;
	CGFloat height = MIN(preferredHeight, size.height);
	CGRect rect = CGRectMake(0, CGRectGetMaxY(_rootContainer.bounds)-height,
		_rootContainer.bounds.size.width, height);
	
	DPGamepad *gamepad = [[DPGamepad alloc] initWithFrame:rect scene:scn];
	[_rootContainer addSubview:gamepad];
	if (_gamepadConfig) {
		[gamepad applyConfiguration:_gamepadConfig];
	}
	gamepad.gamepadDelegate = self;
#ifdef NDOS_X_HOST
    [self configurePlacement:gamepad];
#endif
	return gamepad;
}

- (void)gamepad:(DPGamepad*)gamepad buttonIndex:(DPGamepadButtonIndex)buttonIndex pressed:(BOOL)pressed
{
    // NSLog(@"gamepad %@ %@", [DPGamepad buttonIdForIndex:buttonIndex], pressed?@"DOWN":@"UP");
    
    if (gamepad.editing)
    {
        if (!pressed && !self.presentedViewController) {
            [gamepad releaseInput];
            DPGamepadButtonEditor *ed = [[DPGamepadButtonEditor alloc] init];
            ed.buttonIndex = buttonIndex;
            ed.gamepadConfig = _gamepadConfig;
            ed.title = [DPGamepad buttonIdForIndex:buttonIndex].uppercaseString;
            ed.completionHandler = ^{
                [gamepad applyConfiguration:self->_gamepadConfig];
            };
            UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:ed];
            nav.modalPresentationStyle = UIModalPresentationFormSheet;
            [self presentViewController:nav animated:YES completion:nil];
        }
        return;
    }
    
    if (gamepad.stickMode) {
        if (buttonIndex == DP_GAMEPAD_BUTTON_A) {
            [[DOSPadEmulator sharedInstance] joystickButton:0
                pressed:pressed joystickIndex:0];
            return;
        } else if (buttonIndex == DP_GAMEPAD_BUTTON_X) {
            [[DOSPadEmulator sharedInstance] joystickButton:1
                pressed:pressed joystickIndex:0];
            return;
        }
    }
    
    DPKeyBinding *keyBinding = [_gamepadConfig bindingForButton:buttonIndex];
    if (keyBinding) {
        if (keyBinding.text) {
            if (!pressed) {
                [[DOSPadEmulator sharedInstance] sendText:keyBinding.text];
            }
        } else if (keyBinding.index > 0) {
            [[DOSPadEmulator sharedInstance] sendKey:keyBinding.index pressed:pressed];
        }
    }
}

- (void)gamepad:(DPGamepad*)gamepad didJoystickMoveWithX:(float)x y:(float)y
{
    //NSLog(@"gamepad joy %f %f", x, y);
    if (!gamepad.editing) [[DOSPadEmulator sharedInstance] updateJoystick:0 x:x y:y];
}

- (void)toggleGamepad:(UIButton*)btn
{
    DPGamepad *gamepad = [self findGamepad];
    KeyboardView *kv = [self findKeyboard];
    if (gamepad.isHidden) {
        gamepad.hidden = NO;
        kv.hidden = YES;
    } else {
        gamepad.hidden = YES;
        kv.hidden = NO;
    }
}
// Portrait mode only
- (DPGamepad*)findGamepad
{
    for (UIView *v in _rootContainer.subviews) {
        if ([v isKindOfClass:DPGamepad.class])
            return (DPGamepad*)v;
    }
    return nil;
}


#ifdef NDOS_X_HOST
- (void)configurePlacement:(DPGamepad *)pad
{
    if (!pad) return;
    CGPoint origin = pad.frame.origin;
    pad.frame = _rootContainer.bounds;
    for (UIView *view in pad.subviews)
        view.frame = CGRectOffset(view.frame, origin.x, origin.y);
    NSMutableArray *reserved = [NSMutableArray array];
    for (UIView *view in _rootContainer.subviews) {
        if ([view isKindOfClass:UIControl.class] || view == fullscreenPanel) [reserved addObject:view];
    }
    __weak DPEmulatorViewController *weakSelf = self;
    pad.controlLayout = [[DPGamepadLayout alloc] initWithGamepad:pad editorHost:self.view reservedViews:reserved prepareInput:^{
        [weakSelf.screenView cancelEmulatorTouches];
    }];
}

- (void)showGamepadForInput:(DPFloatingInputType)type
{
    if (!_currentScene.isPortrait) {
        if (type == TAG_INPUT_JOYSTICK) [self createJoystick];
        else [self createGamepad];
        return;
    }
    DPGamepad *gamepad = [self findGamepad];
    [gamepad releaseInput];
    gamepad.tag = type;
    gamepad.stickMode = type == TAG_INPUT_JOYSTICK;
    gamepad.hidden = NO;
    [self findKeyboard].hidden = YES;
}

- (void)gamepadDidChangeMode:(DPGamepad *)gamepad
{
    gamepad.tag=gamepad.stickMode?TAG_INPUT_JOYSTICK:TAG_INPUT_GAMEPAD;
    [self refreshFullscreenPanel];
}

- (void)releaseTouchControls
{
    for (UIView *view in _rootContainer.subviews)
        if ([view isKindOfClass:DPGamepad.class]) [(DPGamepad *)view releaseInput];
}

- (BOOL)checkJoystickAvailable
{
    int status=ndos_x_joystick_status();
    if (status==2) return YES;
    NSString *message=status<0?@"The virtual joystick could not be initialized. Keyboard Gamepad remains available.":
        status==0?@"The emulator is still starting. Try again after the guest appears.":
        @"Set joysticktype=2axis in the [joystick] section of this machine’s .conf file, then fully close and relaunch nDOS-X. Keyboard Gamepad works without joystick hardware.";
    UIAlertController *alert=[UIAlertController alertControllerWithTitle:@"Joystick unavailable" message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
    return NO;
}

- (void)showTouchControls:(UIButton *)sender
{
    if (self.presentedViewController) return;
    [self releaseTouchControls];
    UIAlertController *picker=[UIAlertController alertControllerWithTitle:@"Touch controls" message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    [picker addAction:[UIAlertAction actionWithTitle:@"Keyboard Gamepad" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        [self createFloatingInput:TAG_INPUT_GAMEPAD];
    }]];
    [picker addAction:[UIAlertAction actionWithTitle:@"Joystick" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        [self createFloatingInput:TAG_INPUT_JOYSTICK];
    }]];
    [picker addAction:[UIAlertAction actionWithTitle:@"Hide controls" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        [self removeFloatingInput:TAG_INPUT_GAMEPAD];[self removeFloatingInput:TAG_INPUT_JOYSTICK];
    }]];
    [picker addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    picker.popoverPresentationController.sourceView=sender;
    picker.popoverPresentationController.sourceRect=sender.bounds;
    [self presentViewController:picker animated:YES completion:nil];
}
#endif

//MARK: - Joystick Controls/Delegates
- (void)createJoystick
{
	DPGamepad *gamepad = [self createGamepadHelper];
	gamepad.tag = TAG_INPUT_JOYSTICK;
	gamepad.alpha = [DPSettings shared].floatAlpha;
	gamepad.stickMode = YES;
}




// MARK: - OpenGLES View Delegates
// Screen Resize
-(void)onResize:(CGSize)sizeNew
{
    if (!IsUsableLayoutSize(sizeNew)) return;
    self.screenView.bounds = CGRectMake(0, 0, sizeNew.width, sizeNew.height);
    [self updateScreen];
}

// Apply the landscape preset and size adjustment around the available rectangle's center.
- (CGRect)putScreen:(CGRect)availRect scaleMode:(DPScreenScaleMode)scaleMode
{
	CGFloat cx = CGRectGetMidX(availRect);
	CGFloat cy = CGRectGetMidY(availRect);
	CGFloat w = availRect.size.width;
	CGFloat h = availRect.size.height;

	switch (scaleMode) {
		case DPScreenScaleModeAspectFit4x3:
			if (h * 4 / 3 > w)
				h = w * 3 / 4;
			else
				w = h * 4 / 3;
			break;
		case DPScreenScaleModeAspectFit16x10:
			if (h * 16 / 10 > w)
				h = w * 10 / 16;
			else
				w = h * 16 / 10;
			break;
		case DPScreenScaleModeAspectFit16x9:
			if (h * 16 / 9 > w)
				h = w * 9 / 16;
			else
				w = h * 16 / 9;
			break;
		default:
			break;
	}
    CGFloat multiplier = [DPSettings shared].landscapeSize;
    w *= multiplier;
    h *= multiplier;
	[self scaleScreenViewToSize:CGSizeMake(w, h) center:CGPointMake(cx, cy)];
    return CGRectMake(cx-w/2, cy-h/2, w, h);
}

- (void)fillScreen:(CGRect)availRect
{
	CGFloat cx = CGRectGetMidX(availRect);
	CGFloat cy = CGRectGetMidY(availRect);
	CGFloat w = availRect.size.width;
	CGFloat h = availRect.size.height;
	[self scaleScreenViewToSize:availRect.size center:CGPointMake(cx, cy)];
}

- (void)scaleScreenViewToSize:(CGSize)size center:(CGPoint)center
{
    CGSize source = self.screenView.bounds.size;
    if (!IsUsableLayoutSize(size) || !IsUsableLayoutSize(source)) return;
    self.screenView.transform = CGAffineTransformMakeScale(size.width / source.width, size.height / source.height);
	self.screenView.center = CGPointMake(center.x, center.y);
	if ([DPSettings shared].pixelatedScaling) {
		self.screenView.layer.magnificationFilter = kCAFilterNearest;
		self.screenView.layer.shouldRasterize = YES;
	} else {
		self.screenView.layer.magnificationFilter = kCAFilterLinear;
		self.screenView.layer.shouldRasterize = NO;
	}
}

- (NSString*)currentCycles
{
    AppDelegate *d = (AppDelegate*)[[UIApplication sharedApplication] delegate];
    
    if (d.maxPercent != 0)
    {
        return [NSString stringWithFormat:@"%3d%%", d.maxPercent];
    }
    else
    {
        return [NSString stringWithFormat:@"%4d", d.cycles];
    }
}

- (int)currentFrameskip
{
    AppDelegate *d = (AppDelegate*)[[UIApplication sharedApplication] delegate];
    return d.frameskip;
}


- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    self.screenView.alpha = 1; // Try to fix reboot problem on iPad 3.2.x
    _emulatorVisible = YES;
    [self resumeIfEligible];
    
    if (self.kbdspy && !_settingsPresented)
    {
    	[self.kbdspy becomeFirstResponder];
		[self.view bringSubviewToFront:self.kbdspy];
	}
}

- (void)viewWillDisappear:(BOOL)animated
{
    [super viewWillDisappear:animated];
    _emulatorVisible = NO;
#ifdef NDOS_X_HOST
    [self releaseTouchControls];
#endif
    if ([UIDevice.currentDevice.model isEqual:@"iPad"] && !_currentScene.isPortrait)
    {
        self.screenView.alpha = 0; // Try to fix reboot problem on iPad 3.2.x
    }
    dospad_pause();
}

-(void)willResignActive
{
#ifdef NDOS_X_HOST
    [self releaseTouchControls];
#endif
    [[DPKeyboardManager defaultManager] willResignActive];
}

- (void)resumeIfEligible
{
    if (_emulatorVisible && !_settingsPresented && UIApplication.sharedApplication.applicationState == UIApplicationStateActive)
        dospad_resume();
}

-(void)didBecomeActive
{
    [self resumeIfEligible];
    if (self.kbdspy && !_settingsPresented)
    {
    	[self.kbdspy becomeFirstResponder];
		[self.view bringSubviewToFront:self.kbdspy];
	}
}

//MARK: - Mouse Controls

#ifdef NDOS_X_HOST
- (UIImage *)mouseButtonBackground:(NSString *)asset size:(CGSize)size
{
    NSURL *url = [_controlsTheme.baseURL URLByAppendingPathComponent:asset];
    UIImage *image = [UIImage imageWithContentsOfFile:url.path];
    if (!image) return nil;
    // The shoulder artwork already has 1 pt of padding per side at 80 pt wide.
    // Inset only the artwork to leave a 4 pt gap with no dead zone between clicks.
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [image drawInRect:CGRectInset(context.format.bounds, 1, 0)];
    }];
}
#endif

- (void)createMouseButtonsAt:(CGPoint)origin animated:(BOOL)animated
{
    CGRect frame = FloatingControlFrame(origin, CGSizeMake(200, 40), _rootContainer.bounds);
    UIView *container = [[UIView alloc] initWithFrame:frame];
    container.tag = TAG_INPUT_MOUSE_BUTTONS;
    CGFloat thumbWidth = frame.size.width / 5;
    CGFloat buttonWidth = thumbWidth * 2;
    CGFloat height = frame.size.height;
    
    // Add movable control
    DPThumbView *thumbView = [[DPThumbView alloc] initWithFrame:CGRectMake(0, 0, thumbWidth, height)];
    [container addSubview:thumbView];
    
    UIButton *btnMouseLeft = [[UIButton alloc] initWithFrame:CGRectMake(thumbWidth, 0, buttonWidth, height)];
    UIButton *btnMouseRight = [[UIButton alloc] initWithFrame:CGRectMake(thumbWidth + buttonWidth, 0, buttonWidth, height)];
#ifdef NDOS_X_HOST
    CGSize size = btnMouseLeft.bounds.size;
    UIImage *normal = [self mouseButtonBackground:@"assets/gamepad-top-button.png" size:size];
    UIImage *pressed = [self mouseButtonBackground:@"assets/gamepad-top-button-pressed.png" size:size];

    // Keep the same corner curves and spacing on the narrower drag handle.
    UIImageView *handle = [[UIImageView alloc] initWithImage:
        [normal resizableImageWithCapInsets:UIEdgeInsetsMake(0, 14, 0, 14) resizingMode:UIImageResizingModeStretch]];
    handle.frame = thumbView.bounds;
    [thumbView addSubview:handle];
    UIImageView *grip = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"line.3.horizontal"]];
    grip.tintColor = _controlsTheme.gamepadTextColor;
    grip.contentMode = UIViewContentModeCenter;
    grip.frame = thumbView.bounds;
    [thumbView addSubview:grip];
    thumbView.accessibilityLabel = @"Mouse button handle";

    [btnMouseLeft setTitle:@"L" forState:UIControlStateNormal];
    [btnMouseRight setTitle:@"R" forState:UIControlStateNormal];
    btnMouseLeft.accessibilityLabel = @"Left mouse button";
    btnMouseRight.accessibilityLabel = @"Right mouse button";
    for (UIButton *button in @[btnMouseLeft, btnMouseRight]) {
        button.titleLabel.font = [UIFont systemFontOfSize:14];
        button.titleLabel.layer.shadowOpacity = 0.8;
        button.titleLabel.layer.shadowRadius = 1;
        button.titleLabel.layer.shadowOffset = CGSizeZero;
        [button setTitleColor:_controlsTheme.gamepadTextColor forState:UIControlStateNormal];
        [button setBackgroundImage:normal forState:UIControlStateNormal];
        [button setBackgroundImage:pressed forState:UIControlStateHighlighted];
    }
#else
    thumbView.text = @"☰";
    [btnMouseLeft setImage:[_currentScene getImage:@"assets/mouse-button-left.png"] forState:UIControlStateNormal];
    [btnMouseLeft setImage:[_currentScene getImage:@"assets/mouse-button-left-pressed.png"] forState:UIControlStateHighlighted];
    [btnMouseRight setImage:[_currentScene getImage:@"assets/mouse-button-right.png"] forState:UIControlStateNormal];
    [btnMouseRight setImage:[_currentScene getImage:@"assets/mouse-button-right-pressed.png"] forState:UIControlStateHighlighted];
#endif

    [btnMouseLeft addTarget:self
                    action:@selector(onMouseLeftDown)
          forControlEvents:UIControlEventTouchDown];
    [btnMouseLeft addTarget:self
                    action:@selector(onMouseLeftUp)
          forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    [container addSubview:btnMouseLeft];
    
    [btnMouseRight addTarget:self
                     action:@selector(onMouseRightDown)
           forControlEvents:UIControlEventTouchDown];
    [btnMouseRight addTarget:self
                    action:@selector(onMouseRightUp)
          forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    [container addSubview:btnMouseRight];
    
    [self showFloatingControl:container atFrame:frame animated:animated];
}

- (void)onMouseLeftDown
{
    [self.screenView sendMouseEvent:0 left:YES down:YES];
}

- (void)onMouseLeftUp
{
    [self.screenView sendMouseEvent:0 left:YES down:NO];
}

- (void)onMouseRightDown
{
    [self.screenView sendMouseEvent:0 left:NO down:YES];
}

- (void)onMouseRightUp
{
    [self.screenView sendMouseEvent:0 left:NO down:NO];
}

-(BOOL)onDoubleTap:(CGPoint)pt
{
    // Do nothing
    return NO;
}

-(void)onHold:(CGPoint)pt
{
	if ([DPSettings shared].showMouseHold)
	{
		CGPoint pt2 = [self.screenView convertPoint:pt toView:self.view];
		holdIndicator.center=pt2;
		[self.view bringSubviewToFront:holdIndicator];
		[UIView animateWithDuration:0.3 animations:^{
            self->holdIndicator.alpha = 1;
		}];
	}
}

-(void)cancelHold:(CGPoint)pt
{
    holdIndicator.alpha=0;
}

-(void)onHoldMoved:(CGPoint)pt
{
    CGPoint pt2 = [self.screenView convertPoint:pt toView:self.view];
    holdIndicator.center=pt2;
}

- (void)finishSettings
{
    if (!_settingsPresented) return;
#ifdef NDOS_X_HOST
    [_settingsSheet closeTurboSession];
    _settingsSheet = nil;
#endif
    _settingsPresented = NO;
    dospad_set_settings_open(NO);
    self.view.userInteractionEnabled = YES;
    [[DPKeyboardManager defaultManager] willResignActive];
    [self didBecomeActive];
}

- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController
{
#ifdef NDOS_X_HOST
    if (_engineMenu) { [_engineMenu finish];return; }
#endif
    [self finishSettings];
}

#ifdef NDOS_X_HOST
- (void)showEngineMenu:(id)sender
{
    if (self.presentedViewController || _settingsPresented) return;
    [self releaseTouchControls];
    _settingsPresented=YES;
    [self.view endEditing:YES];
    [self.screenView cancelEmulatorTouches];
    [[DPKeyboardManager defaultManager] willResignActive];
    holdIndicator.alpha=0;
    _engineMenu=[NDOSXMenuViewController new];
    __weak DPEmulatorViewController *weakSelf=self;
    _engineMenu.didFinish=^{
        DPEmulatorViewController *controller=weakSelf;
        if (!controller) return;
        controller->_engineMenu=nil;
        controller->_settingsPresented=NO;
        [controller didBecomeActive];
    };
    UINavigationController *navigation=[[UINavigationController alloc] initWithRootViewController:_engineMenu];
    navigation.modalPresentationStyle=UIModalPresentationFormSheet;
    navigation.preferredContentSize=CGSizeMake(560,680);
    [self presentViewController:navigation animated:YES completion:nil];
    navigation.presentationController.delegate=self;
}
#endif

- (void)showOption:(id)sender
{
    if (self.presentedViewController || _settingsPresented) return;
#ifdef NDOS_X_HOST
    [self releaseTouchControls];
#endif
    _settingsPresented = YES;
    [self.view endEditing:YES];
    [self.screenView cancelEmulatorTouches];
    [[DPKeyboardManager defaultManager] willResignActive];
    holdIndicator.alpha = 0;
    dospad_set_settings_open(YES);
    self.view.userInteractionEnabled = NO;
    DPSettingsViewController *settings = [[DPSettingsViewController alloc] init];
    __weak DPEmulatorViewController *weakSelf = self;
#ifdef NDOS_X_HOST
    _settingsSheet = settings;
#endif
    settings.didFinish = ^{ [weakSelf finishSettings]; };
    UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:settings];
    navigation.modalPresentationStyle = UIModalPresentationFormSheet;
    navigation.preferredContentSize = CGSizeMake(560, 680);
    [self presentViewController:navigation animated:YES completion:nil];
    navigation.presentationController.delegate = self;
}

// MARK: GCMouse Manager
- (void)mouseManager:(DPMouseManager *)manager button:(int)index pressed:(BOOL)pressed
{
    if (dospad_settings_open()) return;
    [self.screenView sendMouseEvent:0 left:index==0 down:pressed];
}

- (void)mouseManager:(DPMouseManager *)manager moveX:(CGFloat)x andY:(CGFloat)y
{
    if (dospad_settings_open()) return;
    CGSize size1 = self.screenView.frame.size;
    CGSize size2 = self.screenView.bounds.size;
    if (!IsUsableLayoutSize(size1) || !IsUsableLayoutSize(size2)) return;
    CGFloat motionX = x / size1.width * size2.width;
    CGFloat motionY = -y / size1.height * size2.height;
    if (isfinite(motionX) && isfinite(motionY))
        [self.screenView sendMouseMotion:0 x:motionX y:motionY];
}

//MARK: - Piano Keyboard
- (void)createPianoKeyboard
{
    NSString *ui_cfg = 0;//get_temporary_merged_file(configPath, get_default_config());
    
    if (ui_cfg != nil)
    {
        piano = [[PianoKeyboard alloc] initWithConfig:ui_cfg section:@"[piano.keybinding]"];
        if (piano)
        {
            [self.view addSubview:piano];
        }
    }
}

// MARK: -  MFi Controller Delegates

-(void) openMfiMapper:(id)sender
{
	// Sometimes we press too early before the emulator sets up
	// configuration file.
	if (![DOSPadEmulator sharedInstance].started)
		return;
		
	if (_mfiMapper) {
		[self.view bringSubviewToFront:_mfiMapper];
		return;
	}

	[self createFloatingInput:TAG_INPUT_KEYBOARD];

	CGRect rect = _rootContainer.bounds;
	rect.size.height -= kbd.frame.size.height+4;
	
	CGFloat maxHeight = 400;
	if (rect.size.height > maxHeight)
	{
		rect.origin.y += (rect.size.height - maxHeight)/2;
		rect.size.height = maxHeight;
	}

	CGFloat maxWidth = rect.size.height * 2;
	if (rect.size.width > maxWidth)
	{
		rect.origin.x = (rect.size.width-maxWidth)/2;
		rect.size.width = maxWidth;
	}

	_mfiMapper = [[MfiGamepadMapperView alloc] initWithFrame:rect configuration:_mfiConfig];
	[_rootContainer addSubview:_mfiMapper];
    kbd.externKeyDelegate = self;
	_mfiMapper.delegate = self;
}

- (void)mfiGamepadMapperDidClose:(MfiGamepadMapperView *)mapper
{
	_mfiMapper = nil;
	[self removeFloatingInput:TAG_INPUT_KEYBOARD];
}

- (void)mfiButton:(MfiGamepadButtonIndex)buttonIndex pressed:(BOOL)pressed atPlayer:(NSInteger)playerIndex
{
#ifdef NDOS_X_HOST
    return;
#endif
    if (dospad_settings_open()) return;
	if (_mfiMapper)
	{
		[_mfiMapper onButton:buttonIndex pressed:pressed atPlayer:playerIndex];
		return;
	}

	if (buttonIndex == MFI_GAMEPAD_BUTTON_A || buttonIndex == MFI_GAMEPAD_BUTTON_X)
	{
		if ([_mfiConfig isJoystickAtPlayer:playerIndex])
		{
			[[DOSPadEmulator sharedInstance] joystickButton:(buttonIndex == MFI_GAMEPAD_BUTTON_A?0:1)
				pressed:pressed joystickIndex:playerIndex];
			return;
		}
	}

	int scancode = [_mfiConfig scancodeForButton:buttonIndex atPlayer:playerIndex];
	if (scancode)
	{
		SDL_SendKeyboardKey( 0, pressed?SDL_PRESSED:SDL_RELEASED, scancode);
	}
}

- (void)mfiJoystickMoveWithX:(float)x y:(float)y atPlayer:(NSInteger)playerIndex
{
#ifdef NDOS_X_HOST
    return;
#endif
    if (dospad_settings_open()) return;
	if (_mfiMapper)
	{
		[_mfiMapper onJoystickMoveWithX:x y:y atPlayer:playerIndex];
		return;
	}
	if ([_mfiConfig isJoystickAtPlayer:playerIndex])
	{
		[[DOSPadEmulator sharedInstance] updateJoystick:playerIndex x:x y:y];
	}
}

- (void)mfiDidUpdatePlayers
{
	NSLog(@"mfi did update players");
	if (_mfiMapper) {
		[_mfiMapper update];
	}
}

-(void)onKeyDown:(KeyView*)k {
	if (_mfiMapper && k.code > 0)
	{
		[_mfiMapper onKey:k.code pressed:YES];
	}
}

-(void)onKeyUp:(KeyView*)k {
	if (_mfiMapper && k.code > 0)
	{
		[_mfiMapper onKey:k.code pressed:YES];
	}
}

-(void) onKeyFunction:(KeyView *)k {
}

// MARK: - DOSEmulatorDelegate

- (void)emulatorWillStart:(DOSPadEmulator *)emulator
{
    _gamepadConfig = [[DPGamepadConfiguration alloc] initWithURL:[NSURL
        fileURLWithPath:emulator.gamepadConfigFile]];
	[[self findGamepad] applyConfiguration:_gamepadConfig];
	_mfiConfig = [[MfiGamepadConfiguration alloc] initWithConfig:emulator.mfiConfigFile];
	_mfiManager = [MfiGamepadManager defaultManager];
	_mfiManager.delegate = self;
 
    [DPMouseManager defaultManager].delegate = self;
    [DPKeyboardManager defaultManager].delegate = self;
}

- (void)emulator:(DOSPadEmulator *)emulator saveScreenshot:(NSString *)path
{
	UIImage *image = [self.screenView capture];
	if (image) {
		[UIImagePNGRepresentation(image) writeToFile:path atomically:YES];
	}
}

-(void)openDriveMountPicker:(DriveMountType)mountType
{
    [self openDriveMountPicker:mountType requiresEmptyPrompt:NO];
}

- (void)openDriveMountPicker:(DriveMountType)mountType requiresEmptyPrompt:(BOOL)requiresEmptyPrompt
{
	NSArray<UTType *> *utis = nil;
	switch (mountType) {
		case DriveMount_Default:
			utis = @[
                [UTType typeWithIdentifier:@"public.folder"],
				[UTType typeWithIdentifier:@"io.turley.ndos-package"],
				[UTType typeWithIdentifier:@"io.turley.dosbox-cdimage"],
				[UTType typeWithIdentifier:@"io.turley.dosbox-diskimage"],
                [UTType typeWithIdentifier:@"io.turley.dosbox-floppyimage"]
			];
			break;
		case DriveMount_Folder:
			utis = @[
                [UTType typeWithIdentifier:@"public.folder"]
            ];
			break;
		case DriveMount_Packages:
			utis = @[
				[UTType typeWithIdentifier:@"io.turley.ndos-package"]
			];
			break;
		case DriveMount_DiskImage:
			utis = @[
				[UTType typeWithIdentifier:@"io.turley.dosbox-diskimage"]
			];
			break;
		case DriveMount_CDImage:
			utis = @[
				[UTType typeWithIdentifier:@"io.turley.dosbox-cdimage"]
			];
			break;
        case DriveMount_FloppyImage:
            utis = @[
                [UTType typeWithIdentifier:@"io.turley.dosbox-floppyimage"]
            ];
            break;
		default:
			break;
	}
    
    /*NSArray<UTType*> * contentTypes = @[[UTType typeWithFilenameExtension: @"p8"
                                                         conformingToType: UTTypeData]];
    UIDocumentPickerViewController *documentPicker = nil;
    documentPicker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes: contentTypes];*/
    
	/*picker = [[UIDocumentPickerViewController alloc]
		initWithDocumentTypes:utis
		inMode:UIDocumentPickerModeOpen];*/
    
    //Examples
    //UTType *type = [UTType typeWithFilenameExtension:@"pdf" conformingToType: UTTypeData];
    //UTType *type = [UTType typeWithIdentifier:@"public.folder"];
    /*NSArray<UTType*> * contentTypes = @[[UTType typeWithFilenameExtension:@"pdf"
                                                         conformingToType: UTTypeData]];*/
    
    UIDocumentPickerViewController *picker;
    picker = [[UIDocumentPickerViewController alloc]initForOpeningContentTypes:utis];
	picker.delegate = self;
    if (requiresEmptyPrompt) _guardedImageMountPicker = picker;
    
    // Make the document picker fullscreen instead of partial
    //picker.modalPresentationStyle = UIModalPresentationOverFullScreen;
    
	if (@available(iOS 13.0, *)) {
		picker.shouldShowFileExtensions = YES;
	}
	if (@available(iOS 11.0, *)) {
		picker.allowsMultipleSelection = YES;
	}
    
	[self presentViewController:picker animated:YES completion:nil];
}

- (void)diskLetterTextFieldChanged:(UITextField *)sender {
    UIAlertController *alertController = (UIAlertController *)self.presentedViewController;
  
    if (alertController) {
        UITextField *diskLetter = alertController.textFields.firstObject;
        UIAlertAction *okAction = alertController.actions.lastObject;
        okAction.enabled = (diskLetter.text.length == 1);
    }
}

- (void)emulator:(DOSPadEmulator *)emulator open:(NSString*)path
{
    [self presentImageMountOptions];
}

- (void)openImageMount:(id)sender
{
    if (self.presentedViewController) return;
    if (![[DOSPadEmulator sharedInstance] canMountImage]) {
        [self showImageMountUnavailable];
        return;
    }
    [self presentImageMountOptions];
}

- (void)showImageMountUnavailable
{
    [self alert:NSLocalizedString(@"Cannot mount image", nil)
        message:NSLocalizedString(@"Return to an empty DOS prompt before mounting an image.", nil)];
}

- (void)presentImageMountOptions
{
    if (self.presentedViewController) return;
    UIAlertController *options = [UIAlertController alertControllerWithTitle:@"Mount Image"
        message:@"Select mounting option. If you have more complex needs (such as defining size or filesystem, use imgmount directly."
        preferredStyle:UIAlertControllerStyleAlert];
    __weak UIAlertController *weakOptions = options;
    NSArray *titles = @[@"Disk Image", @"Floppy Image", @"ISO Image"];
    NSArray *types = @[@(DriveMount_DiskImage), @(DriveMount_FloppyImage), @(DriveMount_CDImage)];
    for (NSUInteger i = 0; i < titles.count; i++) {
        DriveMountType type = [types[i] integerValue];
        [options addAction:[UIAlertAction actionWithTitle:titles[i] style:UIAlertActionStyleDefault
            handler:^(UIAlertAction *action) {
                [weakOptions dismissViewControllerAnimated:YES completion:^{
                    [self presentImageMountPointForType:type];
                }];
            }]];
    }
    [options addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Cancel", nil)
        style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:options animated:YES completion:nil];
}

- (void)presentImageMountPointForType:(DriveMountType)type
{
    UIAlertController *drive = [UIAlertController alertControllerWithTitle:@"Choose Mount Point"
        message:@"Drive name (letter) the image will use" preferredStyle:UIAlertControllerStyleAlert];
    __weak UIAlertController *weakDrive = drive;
    [drive addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.placeholder = NSLocalizedString(@"D", @"Disk Letter");
        [textField addTarget:self action:@selector(diskLetterTextFieldChanged:)
            forControlEvents:UIControlEventEditingChanged];
    }];
    [drive addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Cancel", nil)
        style:UIAlertActionStyleCancel handler:^(UIAlertAction *action) {
            [weakDrive dismissViewControllerAnimated:YES completion:^{
                [[DOSPadEmulator sharedInstance] enableSDLKeyboardInput];
            }];
        }]];
    UIAlertAction *ok = [UIAlertAction actionWithTitle:NSLocalizedString(@"OK", nil)
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [DOSPadEmulator sharedInstance].mountDiskLetter = weakDrive.textFields.firstObject.text;
            [weakDrive.textFields.firstObject resignFirstResponder];
            [weakDrive dismissViewControllerAnimated:YES completion:^{
                [[DOSPadEmulator sharedInstance] enableSDLKeyboardInput];
                [self openDriveMountPicker:type requiresEmptyPrompt:YES];
            }];
        }];
    ok.enabled = NO;
    [drive addAction:ok];
    // Prevent drive-letter typing from also reaching DOS. Restore on every exit.
    [[DOSPadEmulator sharedInstance] disableSDLKeyboardInput];
    [self presentViewController:drive animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller
	didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls
{
	BOOL guardedMount = controller == _guardedImageMountPicker;
    if (guardedMount) _guardedImageMountPicker = nil;
    NSMutableArray<NSURL *> *scopedURLs = [NSMutableArray array];
	NSMutableArray<NSString *> *floppyPaths = [NSMutableArray array];
	NSMutableString *cmd = [NSMutableString string];
	NSFileManager *fm = [NSFileManager defaultManager];
    UTType *test;
    NSString *type;
    NSError *error;
    NSString *diskLetter = [DOSPadEmulator sharedInstance].mountDiskLetter;
                	
	for (NSURL *url in urls) {
        type = nil;
        BOOL scoped = [url startAccessingSecurityScopedResource];
        if (guardedMount && scoped) [scopedURLs addObject:url];
		NSString *ext = url.pathExtension.lowercaseString;
                
        // Don't rely on the file extension. This allows adding additional file extensions per UTI
        // and avoid having to update the code every time.
        // Get the value of the resources uniform type identifier (UTI)
        if([url getResourceValue:&type forKey:NSURLTypeIdentifierKey error:&error]) {
            NSLog(@"Document UTI Selected: %@", type);
        }
        
        if([type isEqualToString:@"io.turley.dosbox-floppyimage"]) {
            NSLog(@"Attempting to mount floppy image %@", url.path);
            [floppyPaths addObject:url.path];
        } else if ([type isEqualToString:@"io.turley.dosbox-diskimage"]) {
            NSLog(@"Attempting to mount disk image %@", url.path);
            [cmd appendFormat:@"imgmount %@ \"%@\" \n", diskLetter, url.path];
        } else if([type isEqualToString:@"io.turley.dosbox-cdimage"]) {
            NSLog(@"Attempting to mount ISO/CUE image %@", url.path);
            [cmd appendFormat:@"imgmount %@ \"%@\" -t iso -fs iso\n", diskLetter, url.path];
        } else {
            NSLog(@"Unknown UTI on selected image. Aborting.");
        }
               
        // Original code that would only look at the size of the selected image to determine
        // whether disk or floppy image. Left for reference. 
		/*if ([ext isEqualToString:@"iso"] || [ext isEqualToString:@"cue"]) {
			[cmd appendFormat:@"imgmount d \"%@\" -t iso -fs iso\n", url.path];
		} else if ([ext isEqualToString:@"img"]) {
			NSDictionary *attrs = [fm attributesOfItemAtPath:url.path error:nil];
			NSNumber *fileSize = [attrs objectForKey:NSFileSize];
			if ([fileSize integerValue] > 2000000) {
				[cmd appendFormat:@"imgmount d \"%@\" -autoinc\n", url.path];
			} else {
				[cmd appendFormat:@"imgmount a \"%@\" -t floppy\n", url.path];
			}
		} else {
			[cmd appendFormat:@"mount d \"%@\" -autoinc\n", url.path];
		}*/
	}
	if (floppyPaths.count) {
        [floppyPaths sortUsingComparator:^NSComparisonResult(NSString *left, NSString *right) {
            NSComparisonResult result = [left.lastPathComponent compare:right.lastPathComponent
                options:NSNumericSearch | NSCaseInsensitiveSearch];
            return result == NSOrderedSame ? [left compare:right options:NSLiteralSearch] : result;
        }];
        [cmd appendFormat:@"imgmount %@", diskLetter];
        for (NSString *path in floppyPaths) {
            [cmd appendFormat:@" \"%@\"", path];
        }
        [cmd appendString:@" -t floppy\n"];
    }
	
    if (guardedMount) {
        // Keep sandbox access until the worker has executed (or rejected) the mount.
        // Dismiss first so an unavailable alert never competes with the picker.
        [controller dismissViewControllerAnimated:YES completion:^{
            void (^finish)(BOOL) = ^(BOOL accepted) {
                for (NSURL *url in scopedURLs) [url stopAccessingSecurityScopedResource];
                if (!accepted) [self showImageMountUnavailable];
            };
            if ([cmd lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 1000) {
                for (NSURL *url in scopedURLs) [url stopAccessingSecurityScopedResource];
                [self alert:@"Can not mount" message:@"Too many items"];
            } else if (cmd.length) {
                [[DOSPadEmulator sharedInstance] sendImageMountCommand:cmd completion:finish];
            } else {
                for (NSURL *url in scopedURLs) [url stopAccessingSecurityScopedResource];
            }
        }];
        return;
    }
	if ([cmd length] > 1000) {
		[self alert:@"Can not mount" message:@"Too many items"];
		return;
	}
	if ([cmd length] > 0)
		[[DOSPadEmulator sharedInstance] sendCommand:cmd];
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller
{
    if (controller == _guardedImageMountPicker) _guardedImageMountPicker = nil;
    NSLog(@"Document picker was canceled");
	// Do nothing
}

- (void)mountDrive:(id)sender
{
    NSMutableArray *actions = [NSMutableArray array];
    
    [actions addObject:[UIAlertAction
        actionWithTitle:@"Folder"
        style:UIAlertActionStyleDefault
        handler:^(UIAlertAction * _Nonnull action) {
            [self openDriveMountPicker:DriveMount_Folder];
        }]];
        
    [actions addObject:[UIAlertAction
        actionWithTitle:@"nDOS Packages"
        style:UIAlertActionStyleDefault
        handler:^(UIAlertAction * _Nonnull action) {
            [self openDriveMountPicker:DriveMount_Packages];
        }]];
        
    [actions addObject:[UIAlertAction
        actionWithTitle:@"Disk images"
        style:UIAlertActionStyleDefault
        handler:^(UIAlertAction * _Nonnull action) {
            [self openDriveMountPicker:DriveMount_DiskImage];
        }]];

    // iPad has a dedicated CDROM drive button for this
    if (![UIDevice.currentDevice.model isEqual:@"iPad"])
    {
        [actions addObject:[UIAlertAction
            actionWithTitle:@"CD Images"
            style:UIAlertActionStyleDefault
            handler:^(UIAlertAction * _Nonnull action) {
                [self openDriveMountPicker:DriveMount_CDImage];
            }]];
    }
    
    [self alert:@"Mount as drive" message:@"Choose an option"
        actions:actions
        source:sender];
}

- (void)mountCDDrive:(id)sender
{
    [self openDriveMountPicker:DriveMount_CDImage];
}


//MARK: - Misc configuration/methods

- (BOOL)prefersHomeIndicatorAutoHidden
{
	return YES;
}

// Deprecated
//- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)interfaceOrientation
//{
//    return YES;
//}

- (BOOL)shouldAutorotate
{
    return true;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations
{
	return UIInterfaceOrientationMaskAll;
}

- (CGRect)safeRootRect
{
	if (@available(iOS 11.0, *))
		return UIEdgeInsetsInsetRect(self.view.bounds, self.view.safeAreaInsets);
	else
		return self.view.bounds;
}

- (BOOL)prefersStatusBarHidden
{
	return YES;
}

- (BOOL)prefersPointerLocked
{
    return YES;
}

@end
