// GowV2Overlay.mm — phone layout v2 overlay injected into build13.
// The built-in shell keeps the launcher; its overlay writer is
// neutralised (tick IMP replaced) and this overlay replaces it in
// game. Same NFSDUO04 hook table, nine icon controls, gestures.
// GowShell.mm — Phase 2 custom launcher shell for God of War iOS.
// Sits in front of DuoKit (closed framework, credited in README only):
// intercepts SDLUIKitDelegate postFinishLaunch after DuoKit's own hook,
// shows the approved mock UI, writes real DK5.* settings, then hands over
// to DuoKit's startMenu and auto-taps Play so its FX / saves setup
// still runs. In-game controls are the shell's own PS2 overlay. If Play is not found, the stock menu stays
// as a safe fallback. FPS/RAM overlay reads the NFSDUO04 presents counter.
// iOS only: convert.sh also builds a native Mac ps2run from the same
// sources, and UIKit does not exist there (run #4 failure).
#include <TargetConditionals.h>
#if TARGET_OS_IOS
#import <UIKit/UIKit.h>
#import <GameController/GameController.h>
#import <CoreText/CoreText.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <mach/mach.h>
#include <os/proc.h>
#include <objc/runtime.h>
#include <cstdint>
#include <cstdlib>
#include <cmath>
#include <cstring>
#include <initializer_list> // range-for over {"..."} in lockGameplayToLandscape; UIKit does not pull this in

extern "C" unsigned char DuoKitHookTable[64];

static uint32_t *presentsPtr() { return reinterpret_cast<uint32_t *>(DuoKitHookTable + 0x14); }
static uint32_t *buttonsPtr() { return reinterpret_cast<uint32_t *>(DuoKitHookTable + 0x08); }
static uint32_t *leftStickPtr() { return reinterpret_cast<uint32_t *>(DuoKitHookTable + 0x0C); }
static uint32_t *rightStickPtr() { return reinterpret_cast<uint32_t *>(DuoKitHookTable + 0x18); }
static NSUserDefaults *defs() { return [NSUserDefaults standardUserDefaults]; }
static UIWindow *g_shellWindow = nil;
static BOOL g_shellShown = NO;
// Session log (Documents/GOW.log, fresh every boot) so a device
// report can show whether the overlay installed and which window
// it ended up in.
static void gowAppendLog(NSString *name, NSString *line) {
    NSString *docs = NSSearchPathForDirectoriesInDomains(
        NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (!docs.length) return;
    NSString *path = [docs stringByAppendingPathComponent:name];
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!fh) {
        [line writeToFile:path atomically:YES
                 encoding:NSUTF8StringEncoding error:nil];
        return;
    }
    [fh seekToEndOfFile];
    [fh writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
    [fh closeFile];
}
static void gowLog(NSString *msg) {
    // Both logs: Hamza sends GOW.log, so v2 proof must live there
    // too, not only in GOW2.log (2026-12-27 screenshot/log verdict).
    NSString *line = [NSString stringWithFormat:@"%@ v2: %@\n",
        [NSDate date], msg];
    gowAppendLog(@"GOW.log", line);
    gowAppendLog(@"GOW2.log", line);
}
static BOOL gowV2Hidden(void) {
    // editorfix2 ROOT: was `|| gowV2Hidden()` infinite recursion ->
    // stack overflow on Touch Layout (sync->hidden) when shown.
    return [defs() boolForKey:@"GOW.touchHidden"] ||
           [defs() boolForKey:@"GOW2.touchHidden"];
}
static void gowDeep(NSString *msg){ gowLog([@"deep editorfix2 " stringByAppendingString:msg]); }
static void gowV2SetHidden(BOOL hidden) {
    [defs() setBool:hidden forKey:@"GOW.touchHidden"];
    [defs() setBool:hidden forKey:@"GOW2.touchHidden"];
    [defs() synchronize];
}
static void gowV2Migrate(void) {
    if ([defs() boolForKey:@"GOW.phoneLayoutV2Fix1"]) return;
    for (NSString *n in @[@"L2", @"L1", @"R1", @"R2", @"dpad", @"lstick",
                          @"rstick", @"triangle", @"square", @"circle",
                          @"cross", @"L3", @"R3", @"select", @"start",
                          @"rage", @"evade", @"magicnext", @"block", @"magic",
                          @"menu", @"action", @"jump", @"atk"])
        [defs() removeObjectForKey:
            [@"GOW.touchLayout." stringByAppendingString:n]];
    [defs() setDouble:0.60 forKey:@"GOW.controlOpacity"];
    [defs() setDouble:1.0 forKey:@"GOW.controlSize"];
    [defs() setBool:YES forKey:@"GOW.fingerLook"]; // swipe evade on
    [defs() setBool:YES forKey:@"GOW.phoneLayoutV2"];
    [defs() setBool:YES forKey:@"GOW.phoneLayoutV2Fix1"];
    gowV2SetHidden(NO);
    gowLog(@"migration phoneLayoutV2Fix1: old positions cleared, opacity 60, controls shown");
}
// Touch control appearance (Touch Layout sliders, read live in game).
// Screenshot style (2026-12-21): cross D-pad with white arrows, ring
// sticks, shape circles, L/R pills, Opacity/Size in the top bar.
// Default opacity 70%, size 100%.
static double gowControlOpacity() {
    double v = [defs() objectForKey:@"GOW.controlOpacity"]
        ? [defs() doubleForKey:@"GOW.controlOpacity"] : 0.70;
    return MAX(0.15, MIN(1.0, v));
}
static double gowControlSize() {
    double v = [defs() objectForKey:@"GOW.controlSize"]
        ? [defs() doubleForKey:@"GOW.controlSize"] : 1.0;
    return MAX(0.70, MIN(1.30, v));
}

// ---- In-game touch overlay: the shell's own full PS2 pad ----
// DuoKit's pad never popped up on device (title screenshot 2026-12-21:
// no DuoKit controls and no L3/R3 extras either, even after pinning
// DK5.touchMode=1 Always On and unhiding DKTouchView every 0.25s), so
// the shell no longer relies on it. This overlay draws and handles
// every control itself as a pass-through subview of the game
// window (installed synchronously at CONTINUE; the separate
// level-500 window version never showed on device), screenshot style: L/R
// pills, cross D-pad with white arrows, ring left stick,
// triangle/square/circle/cross circles, SELECT/START, L3/R3 pills
// (rage = hold both), and finger-look swipe (no right stick).
// Positions come from the Touch Layout editor
// (GOW.touchLayout.*), opacity/size from its sliders, visibility from
// GOW.touchHidden. Input writes the NFSDUO04 hook table directly:
// buttons 0x08 PS2 bit order (select 0, L3 1, R3 2, start 3, up 4,
// right 5, down 6, left 7, L2 8, R2 9, L1 10, R1 11, triangle 12,
// circle 13, cross 14, square 15; bits 8/9 also give L2/R2 full
// pressure), leftStick 0x0C, rightStick 0x18 (x | y << 8 | 0x10000
// while touch owns the stick). DuoKit's own pad is pinned hidden
// (DK5.touchMode = 2) so it cannot double up or block touches.
@interface GowV2LandscapeVC : UIViewController
@end
@implementation GowV2LandscapeVC
- (BOOL)shouldAutorotate { return YES; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskLandscape;
}
@end

@interface GowV2OverlayView : UIView
@property(nonatomic) uint32_t heldBits;
@property(nonatomic) BOOL leftActive;
@property(nonatomic) CGPoint leftVector;   // -1..1
@property(nonatomic) BOOL rightActive;    // right stick or finger look
@property(nonatomic) BOOL editorPreview; // draw even while hidden (editor)
@property(nonatomic) CGPoint rightVector;  // -1..1
- (BOOL)hitAtPoint:(CGPoint)pt; // control, stick zone or evade-swipe zone?
- (void)expirePulses; // clear timed evade / magic-cycle pulses
@end

@interface GowV2ExtrasWindow : UIWindow
@property(nonatomic, assign) GowV2OverlayView *overlay; // owned by root VC view
@end
@implementation GowV2ExtrasWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    // Pass-through everywhere except on a control / look zone, so the
    // game and DuoKit menus keep every other touch. Only while the
    // overlay actually lives in this fallback window.
    if (self.overlay && self.overlay.window == self &&
        !self.overlay.hidden &&
        [self.overlay hitAtPoint:point]) return self.overlay;
    return nil;
}
@end

@implementation GowV2OverlayView {
    NSMutableArray *_touches; // dicts: touch, kind, name, start
    int _magicIndex;          // MAGIC flick cycles D-pad directions
    NSTimeInterval _lastEvadeTap; // EVADE double-tap = DASH
}
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = [UIColor clearColor];
        self.opaque = NO;
        self.contentMode = UIViewContentModeRedraw;
        self.multipleTouchEnabled = YES;
        _touches = [NSMutableArray array];
    }
    return self;
}
// Control geometry, recomputed from bounds + editor prefs so layout,
// opacity and size changes apply live. name, kind, bit, default
// center (normalized), base size.
- (NSArray *)controls {
    double scale = gowControlSize();
    CGSize size = self.bounds.size;
    // name, kind, bit, center x/y, w, h, label, gesture hint.
    // Nine controls only; long-press / double-tap / flick carry
    // the secondary actions, primary actions fire on touch-down
    // so combos and parries never wait for a gesture decision.
    NSArray *defsList = @[
        @[@"block", @"button", @(1u << 10), @0.105, @0.300, @72, @72, @"BLOCK", @""],
        @[@"magic", @"magic", @(1u << 8), @0.215, @0.165, @68, @68, @"MAGIC", @"flick: spell"],
        @[@"rage", @"button", @((1u << 1) | (1u << 2)), @0.500, @0.145, @60, @60, @"RAGE", @""],
        @[@"menu", @"menu", @(1u << 0), @0.925, @0.135, @56, @56, @"MENU", @"hold: power"],
        @[@"lstick", @"lstick", @0, @0.170, @0.720, @120, @120, @"", @""],
        @[@"action", @"action", @(1u << 13), @0.745, @0.460, @72, @72, @"GRAB", @"hold: use"],
        @[@"evade", @"evade", @0, @0.655, @0.680, @72, @72, @"EVADE", @"2x: dash"],
        @[@"jump", @"button", @(1u << 14), @0.755, @0.760, @76, @76, @"JUMP", @""],
        @[@"atk", @"atk", @(1u << 15), @0.885, @0.700, @96, @96, @"ATK", @"hold: heavy"],
    ];
    NSMutableArray *out = [NSMutableArray array];
    for (NSArray *d in defsList) {
        CGFloat nx = [d[3] doubleValue], ny = [d[4] doubleValue];
        NSString *saved = [defs() stringForKey:
            [@"GOW.touchLayout." stringByAppendingString:d[0]]];
        if (saved.length) {
            NSArray *parts = [saved componentsSeparatedByString:@","];
            if (parts.count == 2) {
                nx = [parts[0] doubleValue]; ny = [parts[1] doubleValue];
            }
        }
        CGFloat w = [d[5] doubleValue] * scale, h = [d[6] doubleValue] * scale;
        CGFloat cx = MIN(MAX(nx * size.width, w / 2), size.width - w / 2);
        CGFloat cy = MIN(MAX(ny * size.height, h / 2), size.height - h / 2);
        [out addObject:@{@"name": d[0], @"kind": d[1], @"bit": d[2],
                         @"label": d[7], @"hint": d[8],
                         @"rect": [NSValue valueWithCGRect:
                             CGRectMake(cx - w / 2, cy - h / 2, w, h)]}];
    }
    return out;
}
- (NSDictionary *)controlAtPoint:(CGPoint)pt {
    for (NSDictionary *c in [self controls].reverseObjectEnumerator)
        if (CGRectContainsPoint(CGRectInset([c[@"rect"] CGRectValue], -6, -6), pt))
            return c;
    return nil;
}
- (BOOL)lookZone:(CGPoint)pt {
    // Swipe = evade. God of War has a fixed camera; the right stick
    // is evasion, so a flick in the empty middle/right is a roll in
    // that direction, never a camera move. Controls win first.
    if (![defs() boolForKey:@"GOW.fingerLook"]) return NO;
    CGFloat w = CGRectGetWidth(self.bounds), h = CGRectGetHeight(self.bounds);
    if (pt.y <= h * 0.26) return NO; // top-edge buttons own that row
    return pt.x > w * 0.42;
}
- (BOOL)stickZone:(CGPoint)pt {
    // Floating move stick: the left thumb can land anywhere in the
    // left/bottom area and the stick centers under it.
    CGFloat w = CGRectGetWidth(self.bounds), h = CGRectGetHeight(self.bounds);
    return pt.x < w * 0.42 && pt.y > h * 0.30;
}
- (BOOL)hitAtPoint:(CGPoint)pt {
    if (gowV2Hidden()) return NO;
    return [self controlAtPoint:pt] != nil || [self lookZone:pt] ||
           [self stickZone:pt];
}
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    // The overlay now lives as a subview of the game window itself
    // (the separate level-500 window never showed on device), so it
    // must pass every touch through except on a control / look zone.
    if (self.hidden || self.alpha < 0.01) return nil;
    return [self hitAtPoint:point] ? self : nil;
}
- (void)recompute {
    uint32_t bits = 0;
    BOOL la = NO, ra = NO;
    CGPoint lv = CGPointZero, rv = CGPointZero;
    for (NSDictionary *t in _touches) {
        bits |= [t[@"bits"] unsignedIntValue];
        if ([t[@"kind"] isEqualToString:@"lstick"]) {
            la = YES; lv = [t[@"vector"] CGPointValue];
        } else if ([t[@"kind"] isEqualToString:@"rstick"] ||
                   [t[@"kind"] isEqualToString:@"look"] ||
                   [t[@"kind"] isEqualToString:@"evade"]) {
            ra = YES; rv = [t[@"vector"] CGPointValue];
        }
    }
    self.heldBits = bits;
    self.leftActive = la; self.leftVector = lv;
    self.rightActive = ra; self.rightVector = rv;
    [self setNeedsDisplay];
}
- (void)expirePulses {
    // Per-frame gesture clock (called from the display-link tick):
    // long-press second actions, MAGIC pending cast, pulse expiry.
    // Primary actions already fired on touch-down; nothing here
    // delays a combo, a parry or a QTE press.
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    BOOL changed = NO;
    for (NSMutableDictionary *t in _touches) {
        NSNumber *until = t[@"until"];
        if (until && now > [until doubleValue]) {
            t[@"bits"] = @0;
            t[@"vector"] = [NSValue valueWithCGPoint:CGPointZero];
            [t removeObjectForKey:@"until"];
            changed = YES;
            continue;
        }
        if (!t[@"touch"]) continue; // tap pulse, no finger anymore
        double age = now - [t[@"startTime"] doubleValue];
        NSString *kind = t[@"kind"];
        if (![t[@"longFired"] boolValue] && age >= 0.32 &&
            ([kind isEqualToString:@"atk"] ||
             [kind isEqualToString:@"action"] ||
             [kind isEqualToString:@"menu"])) {
            // ATK hold = HVY/triangle (hold keeps the launcher),
            // GRAB hold = USE/R2 (chests and doors are holds anyway),
            // MENU hold = POWER/Start.
            t[@"bits"] = [kind isEqualToString:@"atk"] ? @(1u << 12)
                       : [kind isEqualToString:@"action"] ? @(1u << 9)
                                                          : @(1u << 3);
            t[@"longFired"] = @YES;
            changed = YES;
        }
        if ([kind isEqualToString:@"magic"] &&
            ![t[@"magicOn"] boolValue] && ![t[@"flicked"] boolValue] &&
            age >= 0.14) {
            // Held MAGIC casts (and keeps casting while held, e.g.
            // Medusa gaze); a flick inside 0.14s changes spell
            // instead and never casts.
            t[@"bits"] = @(1u << 8);
            t[@"magicOn"] = @YES;
            changed = YES;
        }
    }
    if (changed) [self recompute];
    else [self setNeedsDisplay]; // long-press progress rings
}
- (void)updateTouch:(NSMutableDictionary *)t atPoint:(CGPoint)pt {
    NSString *kind = t[@"kind"];
    if ([kind isEqualToString:@"button"]) {
        // Slide between buttons: the bit follows the finger.
        NSDictionary *c = [self controlAtPoint:pt];
        t[@"bits"] = (c && [c[@"kind"] isEqualToString:@"button"])
            ? c[@"bit"] : @0;
        t[@"name"] = c ? c[@"name"] : @"";
    } else if ([kind isEqualToString:@"dpad"]) {
        CGRect r = [t[@"rect"] CGRectValue];
        CGFloat dx = (pt.x - CGRectGetMidX(r)) / (CGRectGetWidth(r) / 2);
        CGFloat dy = (pt.y - CGRectGetMidY(r)) / (CGRectGetHeight(r) / 2);
        uint32_t bits = 0;
        if (dy < -0.30) bits |= 1u << 4;
        if (dx > 0.30) bits |= 1u << 5;
        if (dy > 0.30) bits |= 1u << 6;
        if (dx < -0.30) bits |= 1u << 7;
        t[@"bits"] = @(bits);
    } else if ([kind isEqualToString:@"lstick"] ||
               [kind isEqualToString:@"rstick"]) {
        CGRect r = [t[@"rect"] CGRectValue];
        CGFloat rad = CGRectGetWidth(r) / 2 * 0.72;
        CGFloat dx = (pt.x - CGRectGetMidX(r)) / rad;
        CGFloat dy = (pt.y - CGRectGetMidY(r)) / rad;
        CGFloat len = hypot(dx, dy);
        if (len > 1) { dx /= len; dy /= len; }
        if (len < 0.12) { dx = 0; dy = 0; } // deadzone
        t[@"vector"] = [NSValue valueWithCGPoint:CGPointMake(dx, dy)];
    } else if ([kind isEqualToString:@"magic"]) {
        if ([t[@"magicOn"] boolValue] || [t[@"flicked"] boolValue]) return;
        CGFloat dy = pt.y - [t[@"start"] CGPointValue].y;
        if (fabs(dy) < 24) return;
        // Flick up = next spell, down = previous (D-pad directions).
        static const uint32_t dirs[4] = {1u << 4, 1u << 5, 1u << 6, 1u << 7};
        _magicIndex += (dy < 0) ? 1 : 3;
        t[@"bits"] = @(dirs[_magicIndex & 3]);
        t[@"flicked"] = @YES;
        t[@"until"] = @([NSDate timeIntervalSinceReferenceDate] + 0.18);
    } else if ([kind isEqualToString:@"look"]) {
        // Evade flick: past 28pt, roll at full deflection in the
        // swipe direction for 0.22s, once per touch.
        if (t[@"until"]) return;
        CGPoint start = [t[@"start"] CGPointValue];
        CGFloat dx = pt.x - start.x, dy = pt.y - start.y;
        CGFloat len = hypot(dx, dy);
        if (len < 28) return;
        t[@"vector"] = [NSValue valueWithCGPoint:
            CGPointMake(dx / len, dy / len)];
        t[@"until"] = @([NSDate timeIntervalSinceReferenceDate] + 0.22);
    }
}
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    for (UITouch *touch in touches) {
        CGPoint pt = [touch locationInView:self];
        NSDictionary *c = [self controlAtPoint:pt];
        NSMutableDictionary *t = [NSMutableDictionary dictionary];
        t[@"touch"] = touch;
        t[@"bits"] = @0;
        t[@"vector"] = [NSValue valueWithCGPoint:CGPointZero];
        t[@"start"] = [NSValue valueWithCGPoint:pt];
        t[@"startTime"] = @([NSDate timeIntervalSinceReferenceDate]);
        if (c && [c[@"kind"] isEqualToString:@"evade"]) {
            t[@"kind"] = @"evade"; t[@"name"] = c[@"name"];
            t[@"rect"] = c[@"rect"];
            NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
            if (now - _lastEvadeTap < 0.34) {
                // Double-tap EVADE = DASH (R1 shoulder tackle):
                // same movement family, first tap already rolled.
                t[@"bits"] = @(1u << 11);
                t[@"until"] = @(now + 0.18);
            } else {
                // Roll the way the move stick points, or back
                // toward the camera when the stick is neutral.
                CGPoint v = self.leftActive ? self.leftVector
                                            : CGPointMake(0, 1);
                if (hypot(v.x, v.y) < 0.30) v = CGPointMake(0, 1);
                CGFloat len = hypot(v.x, v.y);
                t[@"vector"] = [NSValue valueWithCGPoint:
                    CGPointMake(v.x / len, v.y / len)];
                t[@"until"] = @(now + 0.22);
            }
            _lastEvadeTap = now;
        } else if (c && ([c[@"kind"] isEqualToString:@"atk"] ||
                         [c[@"kind"] isEqualToString:@"action"])) {
            // Primary fires now (Square / Circle); holding past
            // 0.32s switches to HVY / USE in expirePulses.
            t[@"kind"] = c[@"kind"]; t[@"name"] = c[@"name"];
            t[@"rect"] = c[@"rect"]; t[@"bits"] = c[@"bit"];
        } else if (c && ([c[@"kind"] isEqualToString:@"magic"] ||
                         [c[@"kind"] isEqualToString:@"menu"])) {
            // Pending: MAGIC casts at 0.14s or on release, flick
            // changes spell; MENU tap = pause on release, hold =
            // power-up. Neither is frame-critical.
            t[@"kind"] = c[@"kind"]; t[@"name"] = c[@"name"];
            t[@"rect"] = c[@"rect"];
        } else if (c) {
            t[@"kind"] = c[@"kind"]; t[@"name"] = c[@"name"];
            t[@"rect"] = c[@"rect"];
            [self updateTouch:t atPoint:pt];
        } else if ([self stickZone:pt]) {
            // Floating stick centers under the thumb.
            NSDictionary *stick = nil;
            for (NSDictionary *x in [self controls])
                if ([x[@"name"] isEqualToString:@"lstick"]) stick = x;
            CGRect base = stick ? [stick[@"rect"] CGRectValue]
                                : CGRectMake(0, 0, 120, 120);
            t[@"kind"] = @"lstick"; t[@"name"] = @"lstick";
            t[@"rect"] = [NSValue valueWithCGRect:CGRectMake(
                pt.x - CGRectGetWidth(base) / 2,
                pt.y - CGRectGetHeight(base) / 2,
                CGRectGetWidth(base), CGRectGetHeight(base))];
            [self updateTouch:t atPoint:pt];
        } else if ([self lookZone:pt]) {
            t[@"kind"] = @"look"; t[@"name"] = @"look";
        } else continue;
        [_touches addObject:t];
    }
    [self recompute];
}
- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    for (NSMutableDictionary *t in _touches)
        if ([touches containsObject:t[@"touch"]])
            [self updateTouch:t atPoint:[t[@"touch"] locationInView:self]];
    [self recompute];
}
- (void)endTouches:(NSSet<UITouch *> *)touches {
    [self endTouches:touches cancelled:NO];
}
- (void)endTouches:(NSSet<UITouch *> *)touches cancelled:(BOOL)cancelled {
    NSMutableArray *keep = [NSMutableArray array];
    for (NSMutableDictionary *t in _touches) {
        if (![touches containsObject:t[@"touch"]]) { [keep addObject:t]; continue; }
        // Short MAGIC tap casts, short MENU tap pauses: pulse the
        // bit briefly after release so the game sees a clean press.
        BOOL tapPulse = !cancelled &&
            (([t[@"kind"] isEqualToString:@"magic"] &&
              ![t[@"magicOn"] boolValue] && ![t[@"flicked"] boolValue]) ||
             ([t[@"kind"] isEqualToString:@"menu"] &&
              ![t[@"longFired"] boolValue]));
        if (tapPulse) {
            t[@"bits"] = [t[@"kind"] isEqualToString:@"magic"]
                ? @(1u << 8) : @(1u << 0);
            t[@"until"] = @([NSDate timeIntervalSinceReferenceDate] + 0.14);
            [t removeObjectForKey:@"touch"];
            [keep addObject:t];
        }
    }
    [_touches setArray:keep];
    [self recompute];
}
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self endTouches:touches];
}
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self endTouches:touches cancelled:YES];
}
- (BOOL)isHeld:(NSString *)name {
    for (NSDictionary *t in _touches)
        if ([t[@"name"] isEqualToString:name] &&
            ([t[@"bits"] unsignedIntValue] ||
             [t[@"kind"] isEqualToString:@"lstick"] ||
             [t[@"kind"] isEqualToString:@"evade"] ||
             [t[@"kind"] isEqualToString:@"atk"] ||
             [t[@"kind"] isEqualToString:@"action"] ||
             [t[@"kind"] isEqualToString:@"magic"] ||
             [t[@"kind"] isEqualToString:@"menu"] ||
             [t[@"kind"] isEqualToString:@"rstick"])) return YES;
    return NO;
}
- (void)drawRect:(CGRect)rect {
    if (gowV2Hidden() && !self.editorPreview) return;
    double opacity = gowControlOpacity();
    // Screenshot style at 70%: near-black fills, bright thin
    // borders/glyphs. Fills track the slider; lines floor at 75%.
    CGFloat fillA = (CGFloat)(opacity * 0.80);
    CGFloat lineA = (CGFloat)MAX(opacity, 0.75);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    for (NSDictionary *c in [self controls]) {
        CGRect r = [c[@"rect"] CGRectValue];
        NSString *name = c[@"name"], *kind = c[@"kind"];
        BOOL held = [self isHeld:name];
        UIColor *fill = held
            ? [[UIColor whiteColor] colorWithAlphaComponent:MIN(fillA + 0.20, 0.85)]
            : [[UIColor blackColor] colorWithAlphaComponent:fillA];
        UIColor *line = [[UIColor whiteColor] colorWithAlphaComponent:lineA];
        if ([kind isEqualToString:@"lstick"] || [kind isEqualToString:@"rstick"]) {
            // While a floating-stick touch is down, draw the stick
            // where the thumb landed, not at the editor default.
            for (NSDictionary *t in _touches)
                if ([t[@"kind"] isEqualToString:@"lstick"])
                    r = [t[@"rect"] CGRectValue];
            // Screenshot ring stick: outer ring, inner ring, dark
            // center knob ring that follows the finger.
            CGFloat w = CGRectGetWidth(r), cx = CGRectGetMidX(r), cy = CGRectGetMidY(r);
            UIBezierPath *base = [UIBezierPath bezierPathWithOvalInRect:r];
            [[[UIColor blackColor] colorWithAlphaComponent:fillA * 0.45] setFill];
            [base fill]; [line setStroke]; base.lineWidth = 1; [base stroke];
            UIBezierPath *mid = [UIBezierPath bezierPathWithOvalInRect:
                CGRectMake(cx - w * 0.36, cy - w * 0.36, w * 0.72, w * 0.72)];
            [[[UIColor whiteColor] colorWithAlphaComponent:lineA * 0.75] setStroke];
            mid.lineWidth = 1; [mid stroke];
            CGPoint v = [kind isEqualToString:@"lstick"]
                ? self.leftVector : self.rightVector;
            CGFloat travel = w * 0.20, kr = w * 0.26;
            CGRect knob = CGRectMake(cx + v.x * travel - kr,
                                     cy + v.y * travel - kr, kr * 2, kr * 2);
            UIBezierPath *kp = [UIBezierPath bezierPathWithOvalInRect:knob];
            [[[UIColor blackColor] colorWithAlphaComponent:fillA * 0.70] setFill];
            [kp fill]; [line setStroke]; kp.lineWidth = 1; [kp stroke];
            continue;
        }
        // Icon buttons: dark glass, bronze rim, drawn icon inside,
        // name under it, gesture hint tiny at the bottom, PS2 glyph
        // small in the top-right corner for QTE prompts. Colour by
        // kind, like phone action games: red attack/rage, blue
        // magic, jade movement, gold block/action.
        CGFloat cx = CGRectGetMidX(r), cy = CGRectGetMidY(r);
        CGFloat rad = CGRectGetWidth(r) / 2;
        UIColor *accent = [UIColor whiteColor];
        if ([name isEqualToString:@"atk"] || [name isEqualToString:@"rage"])
            accent = [UIColor colorWithRed:1 green:0.32 blue:0.22 alpha:1];
        else if ([name isEqualToString:@"magic"])
            accent = [UIColor colorWithRed:0.35 green:0.65 blue:1 alpha:1];
        else if ([name isEqualToString:@"jump"] || [name isEqualToString:@"evade"])
            accent = [UIColor colorWithRed:0.35 green:0.95 blue:0.65 alpha:1];
        else if ([name isEqualToString:@"block"] || [name isEqualToString:@"action"])
            accent = [UIColor colorWithRed:1 green:0.78 blue:0.35 alpha:1];
        UIBezierPath *path = [UIBezierPath bezierPathWithOvalInRect:r];
        [[[UIColor blackColor] colorWithAlphaComponent:fillA] setFill];
        [path fill];
        if (held) {
            [[accent colorWithAlphaComponent:0.35] setFill];
            [path fill];
        }
        UIColor *bronze = [UIColor colorWithRed:0.78 green:0.58 blue:0.32
                                          alpha:lineA];
        [bronze setStroke]; path.lineWidth = held ? 2.5 : 1.5; [path stroke];
        UIBezierPath *inner = [UIBezierPath bezierPathWithOvalInRect:
            CGRectInset(r, rad * 0.16, rad * 0.16)];
        [[accent colorWithAlphaComponent:lineA * 0.45] setStroke];
        inner.lineWidth = 1; [inner stroke];
        // Long-press progress ring: fills while the second action
        // charges, so hold gestures are visible, never a surprise.
        for (NSDictionary *tt in _touches) {
            if (![tt[@"name"] isEqualToString:name] || !tt[@"touch"]) continue;
            double limit = [name isEqualToString:@"magic"] ? 0.14 : 0.32;
            double age = [NSDate timeIntervalSinceReferenceDate] -
                         [tt[@"startTime"] doubleValue];
            if (age <= 0.03 || [tt[@"longFired"] boolValue]) continue;
            CGFloat frac = MIN(1.0, age / limit);
            UIBezierPath *arc = [UIBezierPath bezierPath];
            [arc addArcWithCenter:CGPointMake(cx, cy) radius:rad - 3
                startAngle:-M_PI / 2
                  endAngle:-M_PI / 2 + frac * M_PI * 2 clockwise:YES];
            [[accent colorWithAlphaComponent:lineA] setStroke];
            arc.lineWidth = 3; [arc stroke];
        }
        // Icon, centered a little above middle; name below it.
        CGFloat iy = cy - rad * 0.28, s = rad * 0.42;
        UIColor *ink = [[UIColor whiteColor] colorWithAlphaComponent:lineA];
        UIBezierPath *icon = [UIBezierPath bezierPath];
        if ([name isEqualToString:@"atk"]) {
            // Crossed chained blades.
            [icon moveToPoint:CGPointMake(cx - s, iy + s * 0.8)];
            [icon addLineToPoint:CGPointMake(cx + s * 0.55, iy - s * 0.55)];
            [icon addLineToPoint:CGPointMake(cx + s, iy - s)];
            [icon addLineToPoint:CGPointMake(cx + s * 0.25, iy - s * 0.15)];
            [icon moveToPoint:CGPointMake(cx + s, iy + s * 0.8)];
            [icon addLineToPoint:CGPointMake(cx - s * 0.55, iy - s * 0.55)];
            [icon addLineToPoint:CGPointMake(cx - s, iy - s)];
            [icon addLineToPoint:CGPointMake(cx - s * 0.25, iy - s * 0.15)];
        } else if ([name isEqualToString:@"jump"]) {
            for (int k = 0; k < 2; k++) {
                CGFloat yy = iy + s * (0.55 - k * 0.75);
                [icon moveToPoint:CGPointMake(cx - s * 0.8, yy)];
                [icon addLineToPoint:CGPointMake(cx, yy - s * 0.65)];
                [icon addLineToPoint:CGPointMake(cx + s * 0.8, yy)];
            }
        } else if ([name isEqualToString:@"block"]) {
            [icon moveToPoint:CGPointMake(cx, iy - s)];
            [icon addLineToPoint:CGPointMake(cx + s * 0.85, iy - s * 0.55)];
            [icon addCurveToPoint:CGPointMake(cx, iy + s)
                controlPoint1:CGPointMake(cx + s * 0.85, iy + s * 0.35)
                controlPoint2:CGPointMake(cx + s * 0.45, iy + s * 0.8)];
            [icon addCurveToPoint:CGPointMake(cx - s * 0.85, iy - s * 0.55)
                controlPoint1:CGPointMake(cx - s * 0.45, iy + s * 0.8)
                controlPoint2:CGPointMake(cx - s * 0.85, iy + s * 0.35)];
            [icon closePath];
            [icon moveToPoint:CGPointMake(cx, iy - s * 0.6)];
            [icon addLineToPoint:CGPointMake(cx, iy + s * 0.55)];
        } else if ([name isEqualToString:@"evade"]) {
            [icon addArcWithCenter:CGPointMake(cx, iy) radius:s * 0.85
                startAngle:M_PI * 0.15 endAngle:M_PI * 1.55 clockwise:YES];
            CGFloat ax = cx + s * 0.85, ay = iy + s * 0.28;
            [icon moveToPoint:CGPointMake(ax, ay)];
            [icon addLineToPoint:CGPointMake(ax - s * 0.55, ay - s * 0.1)];
            [icon moveToPoint:CGPointMake(ax, ay)];
            [icon addLineToPoint:CGPointMake(ax - s * 0.12, ay + s * 0.55)];
        } else if ([name isEqualToString:@"magic"]) {
            // Flame orb with flick chevrons on both sides.
            [icon moveToPoint:CGPointMake(cx, iy - s)];
            [icon addCurveToPoint:CGPointMake(cx + s * 0.65, iy + s * 0.45)
                controlPoint1:CGPointMake(cx + s * 0.75, iy - s * 0.25)
                controlPoint2:CGPointMake(cx + s * 0.8, iy + s * 0.15)];
            [icon addCurveToPoint:CGPointMake(cx - s * 0.65, iy + s * 0.45)
                controlPoint1:CGPointMake(cx + s * 0.3, iy + s * 0.95)
                controlPoint2:CGPointMake(cx - s * 0.3, iy + s * 0.95)];
            [icon addCurveToPoint:CGPointMake(cx, iy - s)
                controlPoint1:CGPointMake(cx - s * 0.8, iy + s * 0.15)
                controlPoint2:CGPointMake(cx - s * 0.35, iy - s * 0.35)];
            for (int side = -1; side <= 1; side += 2) {
                CGFloat gx = cx + side * s * 1.25;
                [icon moveToPoint:CGPointMake(gx - side * s * 0.22, iy - s * 0.35)];
                [icon addLineToPoint:CGPointMake(gx + side * s * 0.22, iy)];
                [icon addLineToPoint:CGPointMake(gx - side * s * 0.22, iy + s * 0.35)];
            }
        } else if ([name isEqualToString:@"action"]) {
            // Chain hook: grab / use.
            [icon addArcWithCenter:CGPointMake(cx, iy - s * 0.45)
                radius:s * 0.38 startAngle:0 endAngle:M_PI * 2 clockwise:YES];
            [icon moveToPoint:CGPointMake(cx, iy - s * 0.07)];
            [icon addLineToPoint:CGPointMake(cx, iy + s * 0.45)];
            [icon addArcWithCenter:CGPointMake(cx + s * 0.32, iy + s * 0.45)
                radius:s * 0.32 startAngle:M_PI endAngle:M_PI * 0.15
                clockwise:NO];
        } else if ([name isEqualToString:@"menu"]) {
            [icon moveToPoint:CGPointMake(cx - s * 0.38, iy - s * 0.8)];
            [icon addLineToPoint:CGPointMake(cx - s * 0.38, iy + s * 0.8)];
            [icon moveToPoint:CGPointMake(cx + s * 0.38, iy - s * 0.8)];
            [icon addLineToPoint:CGPointMake(cx + s * 0.38, iy + s * 0.8)];
            icon.lineWidth = 5;
        }
        if ([name isEqualToString:@"rage"]) {
            NSString *omega = @"\u03A9";
            UIFont *of = [UIFont systemFontOfSize:rad * 0.95
                                           weight:UIFontWeightBold];
            NSDictionary *oa = @{NSFontAttributeName: of,
                NSForegroundColorAttributeName:
                    [accent colorWithAlphaComponent:lineA]};
            CGSize os = [omega sizeWithAttributes:oa];
            [omega drawAtPoint:CGPointMake(cx - os.width / 2, iy - os.height / 2)
                withAttributes:oa];
        } else {
            [ink setStroke];
            if (![name isEqualToString:@"menu"]) icon.lineWidth = 2.5;
            icon.lineCapStyle = kCGLineCapRound;
            icon.lineJoinStyle = kCGLineJoinRound;
            [icon stroke];
        }
        NSString *label = c[@"label"] ?: @"";
        UIFont *font = [UIFont systemFontOfSize:
            MAX(10, rad * 0.34) * gowControlSize() weight:UIFontWeightBold];
        NSDictionary *attrs = @{NSFontAttributeName: font,
            NSForegroundColorAttributeName: ink};
        CGSize ts = [label sizeWithAttributes:attrs];
        [label drawAtPoint:CGPointMake(cx - ts.width / 2, cy + rad * 0.20)
            withAttributes:attrs];
        NSString *hint = c[@"hint"] ?: @"";
        if (hint.length) {
            UIFont *hf = [UIFont systemFontOfSize:
                MAX(8, rad * 0.24) * gowControlSize()
                weight:UIFontWeightSemibold];
            NSDictionary *ha = @{NSFontAttributeName: hf,
                NSForegroundColorAttributeName:
                    [accent colorWithAlphaComponent:lineA * 0.9]};
            CGSize hs = [hint sizeWithAttributes:ha];
            [hint drawAtPoint:CGPointMake(cx - hs.width / 2,
                                           cy + rad * 0.50)
                withAttributes:ha];
        }
        // PS2 glyph, small in the corner, for QTE prompts.
        NSString *glyphName = [name isEqualToString:@"atk"] ? @"square"
            : [name isEqualToString:@"action"] ? @"circle"
            : [name isEqualToString:@"jump"] ? @"cross" : nil;
        if (glyphName) {
            CGFloat gx = cx + rad * 0.62, gy = cy - rad * 0.62, gr = rad * 0.16;
            UIBezierPath *g = [UIBezierPath bezierPath];
            UIColor *gc = [glyphName isEqualToString:@"square"]
                ? [UIColor colorWithRed:1 green:0.62 blue:0.85 alpha:lineA]
                : [glyphName isEqualToString:@"circle"]
                ? [UIColor colorWithRed:1 green:0.45 blue:0.45 alpha:lineA]
                : [UIColor colorWithRed:0.55 green:0.70 blue:1 alpha:lineA];
            if ([glyphName isEqualToString:@"square"])
                [g appendPath:[UIBezierPath bezierPathWithRect:
                    CGRectMake(gx - gr, gy - gr, gr * 2, gr * 2)]];
            else if ([glyphName isEqualToString:@"circle"])
                [g addArcWithCenter:CGPointMake(gx, gy) radius:gr
                    startAngle:0 endAngle:M_PI * 2 clockwise:YES];
            else {
                [g moveToPoint:CGPointMake(gx - gr, gy - gr)];
                [g addLineToPoint:CGPointMake(gx + gr, gy + gr)];
                [g moveToPoint:CGPointMake(gx + gr, gy - gr)];
                [g addLineToPoint:CGPointMake(gx - gr, gy + gr)];
            }
            [gc setStroke]; g.lineWidth = 2; [g stroke];
        }
        (void)ctx; (void)fill; (void)line;
    }
}
@end

// ---- v2 Touch Layout editor (replaces the old PS2-pad editor) ----
// Same launcher entry (GowShellVC touchLayout), nine phone controls.
// Preview is the real in-game overlay view, so editor positions,
// icons, opacity and size match gameplay exactly.
@interface GowV2EditorView : UIView
@property(nonatomic, strong) GowV2OverlayView *preview;
@property(nonatomic, strong) NSMutableDictionary *handles;
@property(nonatomic, strong) UIView *topBar;
@property(nonatomic, strong) UISlider *opacitySlider;
@property(nonatomic, strong) UISlider *sizeSlider;
@property(nonatomic, strong) UILabel *opacityLabel;
@property(nonatomic, strong) UILabel *sizeLabel;
@property(nonatomic, strong) UIButton *controlsButton;
@property(nonatomic, copy) void (^onClose)(void);
- (void)sync;
@end
@implementation GowV2EditorView
- (NSArray *)editorDefs {
    // name, default center x/y, base w/h — mirrors controls().
    return @[
        @[@"block", @0.105, @0.300, @72, @72],
        @[@"magic", @0.215, @0.165, @68, @68],
        @[@"rage", @0.500, @0.145, @60, @60],
        @[@"menu", @0.925, @0.135, @56, @56],
        @[@"lstick", @0.170, @0.720, @120, @120],
        @[@"action", @0.745, @0.460, @72, @72],
        @[@"evade", @0.655, @0.680, @72, @72],
        @[@"jump", @0.755, @0.760, @76, @76],
        @[@"atk", @0.885, @0.700, @96, @96],
    ];
}
- (UIButton *)barButton:(NSString *)title action:(SEL)action {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    b.titleLabel.adjustsFontSizeToFitWidth = YES;
    b.titleLabel.minimumScaleFactor = 0.7;
    b.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.16];
    b.layer.cornerRadius = 9;
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [self.topBar addSubview:b];
    return b;
}
- (UILabel *)barLabel:(NSString *)text size:(CGFloat)size {
    UILabel *l = [UILabel new];
    l.text = text;
    l.font = [UIFont systemFontOfSize:size weight:UIFontWeightSemibold];
    l.textColor = [UIColor whiteColor];
    l.adjustsFontSizeToFitWidth = YES;
    l.minimumScaleFactor = 0.7;
    [self.topBar addSubview:l];
    return l;
}
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        gowDeep(@"editor init step1 frame"); self.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.35];
        self.preview = [[GowV2OverlayView alloc] initWithFrame:frame];
        self.preview.editorPreview = YES;
        self.preview.userInteractionEnabled = NO;
        [self addSubview:self.preview];
        gowDeep(@"editor init step2 preview ok, handles"); self.handles = [NSMutableDictionary dictionary];
        for (NSArray *d in [self editorDefs]) {
            UIView *h = [UIView new];
            h.accessibilityIdentifier = d[0];
            h.backgroundColor = [UIColor clearColor];
            h.layer.borderColor =
                [[UIColor whiteColor] colorWithAlphaComponent:0.35].CGColor;
            h.layer.borderWidth = 1;
            h.layer.cornerRadius = 12;
            UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc]
                initWithTarget:self action:@selector(dragHandle:)];
            [h addGestureRecognizer:pan];
            [self addSubview:h];
            self.handles[d[0]] = h;
        }
        UIPinchGestureRecognizer *pinch = [[UIPinchGestureRecognizer alloc]
            initWithTarget:self action:@selector(pinchEditor:)];
        [self addGestureRecognizer:pinch];
        gowDeep(@"editor init step3 handles ok, topbar"); self.topBar = [UIView new];
        self.topBar.backgroundColor =
            [[UIColor blackColor] colorWithAlphaComponent:0.74];
        self.topBar.layer.cornerRadius = 14;
        self.topBar.layer.borderWidth = 0.75;
        self.topBar.layer.borderColor =
            [[UIColor whiteColor] colorWithAlphaComponent:0.35].CGColor;
        [self addSubview:self.topBar];
        UIButton *back = [self barButton:@"<" action:@selector(closeEditor)];
        back.backgroundColor = [UIColor clearColor];
        back.tag = 1;
        UILabel *title = [self barLabel:@"Touch Layout" size:18];
        title.tag = 2;
        UILabel *opName = [self barLabel:@"Opacity" size:12]; opName.tag = 3;
        UILabel *szName = [self barLabel:@"Size" size:12]; szName.tag = 4;
        self.opacityLabel = [self barLabel:@"60%" size:12];
        self.opacityLabel.textAlignment = NSTextAlignmentRight;
        self.sizeLabel = [self barLabel:@"100%" size:12];
        self.sizeLabel.textAlignment = NSTextAlignmentRight;
        self.opacitySlider = [UISlider new];
        self.opacitySlider.minimumValue = 0.15;
        self.opacitySlider.maximumValue = 1.0;
        [self.opacitySlider addTarget:self action:@selector(opacityChanged:)
                     forControlEvents:UIControlEventValueChanged];
        [self.topBar addSubview:self.opacitySlider];
        self.sizeSlider = [UISlider new];
        self.sizeSlider.minimumValue = 0.70;
        self.sizeSlider.maximumValue = 1.30;
        [self.sizeSlider addTarget:self action:@selector(sizeChanged:)
                  forControlEvents:UIControlEventValueChanged];
        [self.topBar addSubview:self.sizeSlider];
        for (UISlider *sl in @[self.opacitySlider, self.sizeSlider]) {
            sl.minimumTrackTintColor =
                [UIColor colorWithRed:0.70 green:0.13 blue:0.17 alpha:1];
            sl.maximumTrackTintColor = [UIColor whiteColor];
            sl.thumbTintColor = [UIColor whiteColor];
        }
        UIButton *reset = [self barButton:@"Reset" action:@selector(resetLayout)];
        reset.tag = 5;
        self.controlsButton = [self barButton:@"Controls"
                                       action:@selector(toggleControls)];
        UIButton *done = [self barButton:@"Done" action:@selector(closeEditor)];
        done.tag = 6;
        done.backgroundColor =
            [UIColor colorWithRed:0.70 green:0.13 blue:0.17 alpha:1];
        UILabel *hint = [UILabel new];
        hint.text = @"Drag to move  •  pinch to resize  •  hold / double-tap / flick = second action";
        hint.font = [UIFont systemFontOfSize:12];
        hint.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.9];
        hint.textAlignment = NSTextAlignmentCenter;
        hint.adjustsFontSizeToFitWidth = YES;
        hint.minimumScaleFactor = 0.7;
        hint.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.72];
        hint.layer.cornerRadius = 16;
        hint.clipsToBounds = YES;
        hint.tag = 7;
        hint.userInteractionEnabled = NO;
        [self addSubview:hint];
        gowDeep(@"editor init step4 done");
    }
    return self;
}
- (void)sync {
    gowDeep([NSString stringWithFormat:@"editor sync enter hidden=%d", gowV2Hidden()]);
    double opacity = gowControlOpacity(), scale = gowControlSize();
    self.opacitySlider.value = (float)opacity;
    self.opacityLabel.text =
        [NSString stringWithFormat:@"%.0f%%", opacity * 100];
    self.sizeSlider.value = (float)scale;
    self.sizeLabel.text = [NSString stringWithFormat:@"%.0f%%", scale * 100];
    self.preview.alpha = gowV2Hidden() ? 0.45 : 1.0;
    self.controlsButton.alpha = gowV2Hidden() ? 0.45 : 1.0;
    [self.preview setNeedsDisplay];
    [self setNeedsLayout];
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect b = self.bounds;
    CGFloat W = CGRectGetWidth(b), H = CGRectGetHeight(b);
    if (W <= 0 || H <= 0) return;
    self.preview.frame = b;
    double scale = gowControlSize();
    for (NSArray *d in [self editorDefs]) {
        CGFloat nx = [d[1] doubleValue], ny = [d[2] doubleValue];
        NSString *saved = [defs() stringForKey:
            [@"GOW.touchLayout." stringByAppendingString:d[0]]];
        if (saved.length) {
            NSArray *parts = [saved componentsSeparatedByString:@","];
            if (parts.count == 2) {
                nx = [parts[0] doubleValue]; ny = [parts[1] doubleValue];
            }
        }
        CGFloat w = [d[3] doubleValue] * scale;
        CGFloat h = [d[4] doubleValue] * scale;
        CGFloat cx = MIN(MAX(nx * W, w / 2), W - w / 2);
        CGFloat cy = MIN(MAX(ny * H, h / 2), H - h / 2);
        UIView *handle = self.handles[d[0]];
        handle.frame = CGRectInset(
            CGRectMake(cx - w / 2, cy - h / 2, w, h), -6, -6);
    }
    CGFloat margin = 16;
    self.topBar.frame = CGRectMake(margin, 8, W - margin * 2, 52);
    CGFloat bw = CGRectGetWidth(self.topBar.bounds);
    UIView *back = [self.topBar viewWithTag:1];
    UIView *title = [self.topBar viewWithTag:2];
    UIView *opName = [self.topBar viewWithTag:3];
    UIView *szName = [self.topBar viewWithTag:4];
    UIView *reset = [self.topBar viewWithTag:5];
    UIView *done = [self.topBar viewWithTag:6];
    back.frame = CGRectMake(6, 8, 28, 36);
    title.frame = CGRectMake(36, 8, 118, 36);
    CGFloat sliderW = MAX(70, (bw - 36 - 118 - 78 - 86 - 78 - 70) / 2);
    CGFloat x = 160;
    opName.frame = CGRectMake(x, 4, sliderW - 44, 16);
    self.opacityLabel.frame = CGRectMake(x + sliderW - 44, 4, 44, 16);
    self.opacitySlider.frame = CGRectMake(x, 20, sliderW, 28);
    x += sliderW + 16;
    szName.frame = CGRectMake(x, 4, sliderW - 44, 16);
    self.sizeLabel.frame = CGRectMake(x + sliderW - 44, 4, 44, 16);
    self.sizeSlider.frame = CGRectMake(x, 20, sliderW, 28);
    x += sliderW + 16;
    reset.frame = CGRectMake(x, 8, 70, 36);
    self.controlsButton.frame = CGRectMake(x + 78, 8, 86, 36);
    done.frame = CGRectMake(bw - 86, 8, 78, 36);
    UIView *hint = [self viewWithTag:7];
    CGFloat hintW = MIN(W - 32, 560);
    hint.frame = CGRectMake((W - hintW) / 2, H * 0.90, hintW, 32);
    [self bringSubviewToFront:self.topBar];
    [self bringSubviewToFront:hint];
}
- (void)dragHandle:(UIPanGestureRecognizer *)pan {
    UIView *h = pan.view;
    CGPoint move = [pan translationInView:self];
    CGFloat W = CGRectGetWidth(self.bounds), H = CGRectGetHeight(self.bounds);
    CGFloat x = MIN(MAX(h.center.x + move.x, 30), W - 30);
    CGFloat y = MIN(MAX(h.center.y + move.y, 30), H - 30);
    h.center = CGPointMake(x, y);
    [pan setTranslation:CGPointZero inView:self];
    [defs() setObject:[NSString stringWithFormat:@"%.4f,%.4f", x / W, y / H]
               forKey:[@"GOW.touchLayout."
                   stringByAppendingString:h.accessibilityIdentifier]];
    [self.preview setNeedsDisplay];
    if (pan.state == UIGestureRecognizerStateEnded ||
        pan.state == UIGestureRecognizerStateCancelled) {
        [defs() synchronize];
        [self setNeedsLayout];
    }
}
- (void)pinchEditor:(UIPinchGestureRecognizer *)pinch {
    if (pinch.state != UIGestureRecognizerStateChanged) return;
    double v = MAX(0.70, MIN(1.30, gowControlSize() * pinch.scale));
    pinch.scale = 1.0;
    [defs() setDouble:v forKey:@"GOW.controlSize"];
    [defs() synchronize];
    [self sync];
}
- (void)opacityChanged:(UISlider *)sl {
    [defs() setDouble:sl.value forKey:@"GOW.controlOpacity"];
    [defs() synchronize];
    [self sync];
}
- (void)sizeChanged:(UISlider *)sl {
    [defs() setDouble:sl.value forKey:@"GOW.controlSize"];
    [defs() synchronize];
    [self sync];
}
- (void)resetLayout {
    for (NSArray *d in [self editorDefs])
        [defs() removeObjectForKey:
            [@"GOW.touchLayout." stringByAppendingString:d[0]]];
    [defs() setDouble:0.60 forKey:@"GOW.controlOpacity"];
    [defs() setDouble:1.0 forKey:@"GOW.controlSize"];
    [defs() synchronize];
    gowLog(@"editor reset to v2 defaults");
    [self sync];
}
- (void)toggleControls {
    gowV2SetHidden(!gowV2Hidden());
    [defs() setInteger:2 forKey:@"DK5.touchMode"];
    [defs() synchronize];
    [self sync];
}
- (void)closeEditor {
    self.hidden = YES;
    if (self.onClose) self.onClose();
}
@end

@interface GowV2TouchExtras : NSObject
@property(nonatomic, strong) GowV2ExtrasWindow *window; // fallback only
@property(nonatomic, strong) GowV2OverlayView *overlay;
@property(nonatomic, strong) CADisplayLink *link;
@property(nonatomic) NSInteger tickCount;
@property(nonatomic) BOOL leftWasActive;
@property(nonatomic) BOOL rightWasActive;
@property(nonatomic) CGSize lastBounds;
- (void)tick;
@end
@implementation GowV2TouchExtras
- (void)hideDuoKitPad {
    // Own overlay replaces DuoKit's pad: keep every DuoKit pad
    // container/control hidden so it cannot double up, sit invisible
    // over the game eating touches, or fight the hook table.
    Class classes[6];
    classes[0] = objc_getClass("DKTouchView");
    classes[1] = objc_getClass("DKPadView");
    classes[2] = objc_getClass("DKDPad");
    classes[3] = objc_getClass("DKFaceButtons");
    classes[4] = objc_getClass("DKStick");
    classes[5] = objc_getClass("DKPadButton");
    for (UIScene *s in [UIApplication sharedApplication].connectedScenes) {
        if (![s isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)s).windows) {
            if (w == self.window) continue;
            NSMutableArray *stack = [NSMutableArray arrayWithObject:w];
            while (stack.count) {
                UIView *x = stack.lastObject; [stack removeLastObject];
                for (int i = 0; i < 6; i++)
                    if (classes[i] && [x isKindOfClass:classes[i]]) {
                        x.hidden = YES;
                        x.userInteractionEnabled = NO;
                    }
                [stack addObjectsFromArray:x.subviews];
            }
        }
    }
}
- (void)writeStick:(uint32_t *)ptr vector:(CGPoint)v active:(BOOL)active
          wasActive:(BOOL *)wasActive {
    if (active) {
        uint32_t x = (uint32_t)lround(128 + v.x * 127);
        uint32_t y = (uint32_t)lround(128 + v.y * 127);
        if (x > 255) x = 255;
        if (y > 255) y = 255;
        __atomic_store_n(ptr, x | (y << 8) | 0x10000u, __ATOMIC_RELAXED);
        *wasActive = YES;
    } else if (*wasActive) {
        *wasActive = NO;
        // Recenter, then release ownership so a controller drives again.
        __atomic_store_n(ptr, 128u | (128u << 8) | 0x10000u, __ATOMIC_RELAXED);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.06 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            __atomic_store_n(ptr, 128u | (128u << 8), __ATOMIC_RELAXED);
        });
    }
}
- (UIWindow *)targetWindow {
    // The window the player actually sees: key window first, then
    // any visible non-shell window, then the shell window itself
    // (CONTINUE was just pressed and DuoKit has not built its
    // window yet; the watchdog moves the overlay over when it does).
    UIWindow *visible = nil;
    for (UIScene *s in [UIApplication sharedApplication].connectedScenes) {
        if (![s isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)s).windows) {
            if (w == g_shellWindow || w == self.window || w.hidden) continue;
            if (w.isKeyWindow) return w;
            if (w.rootViewController) visible = w;
        }
    }
    if (visible) return visible;
    if (g_shellWindow && !g_shellWindow.hidden) return g_shellWindow;
    return nil;
}
- (void)ensureOverlayVisible {
    UIWindow *target = [self targetWindow];
    if (!target) {
        // No window at all yet: fall back to the extras window in
        // the shell scene so the overlay exists somewhere visible.
        if (!self.window && g_shellWindow.windowScene) {
            self.window = [[GowV2ExtrasWindow alloc]
                initWithWindowScene:g_shellWindow.windowScene];
            self.window.backgroundColor = [UIColor clearColor];
            self.window.opaque = NO;
            self.window.windowLevel = 500;
            self.window.rootViewController = [GowV2LandscapeVC new];
            self.window.rootViewController.view.backgroundColor =
                [UIColor clearColor];
            self.window.rootViewController.view.opaque = NO;
            self.window.overlay = self.overlay;
        }
        target = self.window;
        if (!target) return;
    }
    if (target.hidden) [target setHidden:NO];
    if (target != self.window && self.window && !self.window.hidden)
        [self.window setHidden:YES]; // fallback no longer needed
    UIView *host = (target == self.window)
        ? target.rootViewController.view : (UIView *)target;
    if (self.overlay.superview != host) {
        [self.overlay removeFromSuperview];
        self.overlay.frame = host.bounds;
        self.overlay.autoresizingMask =
            UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [host addSubview:self.overlay];
        gowLog([NSString stringWithFormat:
            @"overlay in %@ level %.0f key %d bounds %@",
            NSStringFromClass([target class]), target.windowLevel,
            target.isKeyWindow, NSStringFromCGRect(host.bounds)]);
        [self.overlay setNeedsDisplay];
    }
    [host bringSubviewToFront:self.overlay];
    if (!CGRectEqualToRect(self.overlay.frame, host.bounds))
        self.overlay.frame = host.bounds;
    CGSize b = host.bounds.size;
    if (!CGSizeEqualToSize(b, self.lastBounds)) {
        self.lastBounds = b;
        [self.overlay setNeedsDisplay];
    }
    self.overlay.alpha = 1;
    self.overlay.userInteractionEnabled = YES;
}
- (void)tick {
    BOOL hidden = gowV2Hidden();
    [self ensureOverlayVisible];
    self.overlay.hidden = hidden;
    // Re-assert ~4x/sec: DuoKit may rebuild its pad, and opacity /
    // size / layout / finger-look changes apply live.
    if ((self.tickCount++ % 15) == 0) {
        [self hideDuoKitPad];
        [self.overlay setNeedsDisplay];
    }
    // Own overlay is the only touch writer (DuoKit pad hidden):
    // publish held bits every frame so nothing can drop them.
    __atomic_store_n(buttonsPtr(), hidden ? 0 : self.overlay.heldBits,
                     __ATOMIC_RELAXED);
    [self.overlay expirePulses];
    BOOL la = !hidden && self.overlay.leftActive;
    BOOL ra = !hidden && self.overlay.rightActive;
    [self writeStick:leftStickPtr() vector:self.overlay.leftVector
              active:la wasActive:&_leftWasActive];
    [self writeStick:rightStickPtr() vector:self.overlay.rightVector
              active:ra wasActive:&_rightWasActive];
}
@end
static GowV2TouchExtras *g_v2extras = nil;
static void installV2TouchExtras(void) {
    // Synchronous, at CONTINUE: controls must appear the moment
    // CONTINUE is pressed, not after DuoKit's menu/auto-Play dance.
    // The old install waited 0.5s after handover and put the overlay
    // in its own level-500 window, which never showed on device.
    // Now the overlay is a subview of the real game window (same
    // path as the FPS HUD), and the per-frame watchdog re-parents
    // and re-shows it whenever DuoKit swaps windows.
    if (g_v2extras) { [g_v2extras tick]; return; }
    GowV2TouchExtras *extras = [GowV2TouchExtras new];
    extras.overlay = [[GowV2OverlayView alloc]
        initWithFrame:[UIScreen mainScreen].bounds];
    extras.overlay.autoresizingMask =
        UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    extras.overlay.hidden = NO;
    g_v2extras = extras;
    extras.link = [CADisplayLink displayLinkWithTarget:extras
                                              selector:@selector(tick)];
    [extras.link addToRunLoop:[NSRunLoop mainRunLoop]
                      forMode:NSRunLoopCommonModes];
    gowLog(@"overlay installed (nine controls)");
    [extras tick];
}


// ---- injection entry: hook launcher editor + in-game overlay ----
static void gowv2_noop_tick(id self, SEL cmd) {}
static NSTimer *g_v2poll = nil;
static BOOL gowv2_oldOverlayPresent(void) {
    Class old = objc_getClass("GowOverlayView");
    if (!old) return NO;
    BOOL found = NO;
    for (UIScene *s in [UIApplication sharedApplication].connectedScenes) {
        if (![s isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)s).windows) {
            NSMutableArray *stack = [NSMutableArray arrayWithObject:w];
            while (stack.count) {
                UIView *x = stack.lastObject; [stack removeLastObject];
                if ([x isKindOfClass:old]) {
                    x.hidden = YES;
                    x.userInteractionEnabled = NO;
                    found = YES;
                }
                [stack addObjectsFromArray:x.subviews];
            }
        }
    }
    return found;
}
// GowShellVC hooks. Exact class/methods mapped from GowShell.mm and
// verified in the build13 binary strings: GowShellVC, touchLayout,
// viewDidLoad, viewWillLayoutSubviews, closeTouchEditor,
// applySettings, setTouchHidden:, continueTapped.
typedef void (*GowVoidIMP)(id, SEL);
typedef void (*GowBoolIMP)(id, SEL, BOOL);
static GowVoidIMP g_origViewDidLoad = NULL;
static GowVoidIMP g_origViewWillLayout = NULL;
static GowVoidIMP g_origCloseEditor = NULL;
static GowVoidIMP g_origApplySettings = NULL;
static GowBoolIMP g_origSetTouchHidden = NULL;
static GowVoidIMP g_origContinue = NULL;
static const void *kGowV2EditorKey = &kGowV2EditorKey;

static GowV2EditorView *gowv2_editorFor(id shell, BOOL create) {
    GowV2EditorView *ed = objc_getAssociatedObject(shell, kGowV2EditorKey);
    if (!ed && create) {
        UIView *host = ((UIViewController *)shell).view;
        ed = [[GowV2EditorView alloc] initWithFrame:host.bounds];
        ed.autoresizingMask =
            UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        ed.hidden = YES;
        __weak id weakShell = shell;
        ed.onClose = ^{
            id strongShell = weakShell;
            if (!strongShell) return;
            @try {
                [strongShell setValue:@NO forKey:@"touchEditorOpen"];
                UIView *old = [strongShell valueForKey:@"touchEditor"];
                old.hidden = YES;
            } @catch (__unused NSException *e) {}
            [(UIViewController *)strongShell
                setNeedsUpdateOfSupportedInterfaceOrientations];
            gowLog(@"v2 editor closed");
        };
        [host addSubview:ed];
        objc_setAssociatedObject(shell, kGowV2EditorKey, ed,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return ed;
}
static void gowv2_hideOldEditor(id shell) {
    @try {
        UIView *old = [shell valueForKey:@"touchEditor"];
        if (old) { old.hidden = YES; old.userInteractionEnabled = NO; }
    } @catch (__unused NSException *e) {}
}
static void gowv2_relabel(UIView *v) {
    if ([v isKindOfClass:[UILabel class]]) {
        UILabel *l = (UILabel *)v;
        if ([l.text isEqualToString:@"Finger look"])
            l.text = @"Swipe evade";
        else if ([l.text containsString:@"PS2 buttons"])
            l.text = @"Phone layout  •  edit";
    }
    for (UIView *sub in v.subviews) gowv2_relabel(sub);
}
static BOOL gowv2_editorOpen(id shell) {
    @try {
        return [[shell valueForKey:@"touchEditorOpen"] boolValue];
    } @catch (__unused NSException *e) { return NO; }
}
static BOOL g_showingEditor=NO;
static void gowv2_showEditor(id shell) {
    if (g_showingEditor) { gowDeep(@"showEditor reentry skipped"); return; }
    g_showingEditor=YES;
    @try {
    gowDeep([NSString stringWithFormat:@"showEditor enter shell=%@ bounds=%@", NSStringFromClass([shell class]), NSStringFromCGRect(((UIViewController*)shell).view.bounds)]);
    UIView *host = ((UIViewController *)shell).view;
    BOOL landscape =
        CGRectGetWidth(host.bounds) > CGRectGetHeight(host.bounds);
    gowv2_hideOldEditor(shell);
    GowV2EditorView *ed = gowv2_editorFor(shell, YES);
    ed.frame = host.bounds;
    if (landscape) {
        BOOL wasHidden = ed.hidden;
        ed.hidden = NO;
        [host bringSubviewToFront:ed];
        [ed sync];
        [ed layoutIfNeeded];
        if (wasHidden) gowLog(@"v2 editor opened (nine controls)");
    } else {
        ed.hidden = YES; gowDeep(@"showEditor portrait, waiting rotation");
    }
    gowDeep([NSString stringWithFormat:@"showEditor exit ed=%@ hidden=%d frame=%@", NSStringFromClass([ed class]), ed.hidden, NSStringFromCGRect(ed.frame)]);
    } @catch (NSException *e) { gowDeep([NSString stringWithFormat:@"showEditor EXCEPTION %@ %@ %@", e.name,e.reason,e.callStackSymbols]); }
    g_showingEditor=NO;
}
static void gowv2_viewDidLoad(id self, SEL cmd) { gowDeep(@"hook viewDidLoad enter");
    if (g_origViewDidLoad) g_origViewDidLoad(self, cmd);
    gowv2_hideOldEditor(self);
    gowv2_relabel(((UIViewController *)self).view);
    gowLog(@"dylib loaded, launcher editor hook active editorfix2");
}
static void gowv2_viewWillLayout(id self, SEL cmd) {
    static int layoutCount=0; layoutCount++;
    if (layoutCount<5 || gowv2_editorOpen(self)) gowDeep([NSString stringWithFormat:@"hook viewWillLayout enter #%d open=%d bounds=%@",layoutCount,gowv2_editorOpen(self),NSStringFromCGRect(((UIViewController*)self).view.bounds)]);
    if (g_origViewWillLayout) g_origViewWillLayout(self, cmd);
    // Original may have unhidden the old PS2 editor; never show it.
    gowv2_hideOldEditor(self);
    gowv2_relabel(((UIViewController *)self).view);
    if (gowv2_editorOpen(self)) {
        gowv2_showEditor(self);
    } else {
        GowV2EditorView *ed = gowv2_editorFor(self, NO);
        if (ed) { ed.hidden = YES; ed.frame =
            ((UIViewController *)self).view.bounds; }
    }
}
static void gowv2_touchLayout(id self, SEL cmd) {
    gowDeep([NSString stringWithFormat:@"hook touchLayout enter self=%@ sel=%@", NSStringFromClass([self class]), NSStringFromSelector(cmd)]);
    gowV2Migrate(); gowDeep(@"hook touchLayout migrate ok");
    @try { [self setValue:@YES forKey:@"touchEditorOpen"]; }
    @catch (__unused NSException *e) {}
    if ([self respondsToSelector:@selector(requestLandscape)])
        [self performSelector:@selector(requestLandscape)];
    gowDeep(@"hook touchLayout before showEditor"); gowv2_showEditor(self); gowDeep(@"hook touchLayout exit");
}
static void gowv2_closeEditor(id self, SEL cmd) { gowDeep(@"hook closeTouchEditor enter");
    if (g_origCloseEditor) g_origCloseEditor(self, cmd);
    GowV2EditorView *ed = gowv2_editorFor(self, NO);
    if (ed) ed.hidden = YES;
    gowv2_hideOldEditor(self);
}
static void gowv2_applySettings(id self, SEL cmd) {
    if (g_origApplySettings) g_origApplySettings(self, cmd);
    gowV2Migrate();
}
static void gowv2_setTouchHidden(id self, SEL cmd, BOOL hidden) { gowDeep([NSString stringWithFormat:@"hook setTouchHidden enter %d",hidden]);
    if (g_origSetTouchHidden) g_origSetTouchHidden(self, cmd, hidden);
    gowV2SetHidden(hidden);
    GowV2EditorView *ed = gowv2_editorFor(self, NO);
    if (ed) [ed sync];
}
static void gowv2_continue(id self, SEL cmd) { gowDeep(@"hook continueTapped enter");
    gowV2Migrate();
    gowV2SetHidden(NO); // CONTINUE forces controls shown, both keys
    GowV2EditorView *ed = gowv2_editorFor(self, NO);
    if (ed) ed.hidden = YES;
    gowLog(@"CONTINUE: v2 controls forced shown");
    if (g_origContinue) g_origContinue(self, cmd);
}
static void gowv2_hook(Class cls, SEL sel, IMP imp, IMP *origOut,
                       const char *name) {
    Method m = cls ? class_getInstanceMethod(cls, sel) : NULL;
    if (!m) {
        gowLog([NSString stringWithFormat:@"hook MISSING %s", name]);
        return;
    }
    IMP orig = method_setImplementation(m, imp);
    if (origOut) *origOut = orig;
    gowLog([NSString stringWithFormat:@"hook ok %s", name]);
}
__attribute__((constructor)) static void gowv2_install(void) {
    gowLog(@"dylib constructor loaded (editorfix2 crashfix+deep)");
    NSSetUncaughtExceptionHandler([](NSException *e){
        gowDeep([NSString stringWithFormat:@"UNCAUGHT %@ %@ stack=%@", e.name, e.reason, e.callStackSymbols]);
    });
    // Stop the built-in overlay writer: its tick would publish
    // zero buttons over ours every frame.
    Class extras = objc_getClass("GowTouchExtras");
    if (extras) {
        Method m = class_getInstanceMethod(extras, @selector(tick));
        if (m) method_setImplementation(m, (IMP)gowv2_noop_tick);
        gowLog(@"hook ok GowTouchExtras tick neutralised");
    } else {
        gowLog(@"hook MISSING GowTouchExtras");
    }
    Class shell = objc_getClass("GowShellVC");
    if (shell) {
        gowv2_hook(shell, @selector(viewDidLoad),
                   (IMP)gowv2_viewDidLoad, (IMP *)&g_origViewDidLoad,
                   "GowShellVC viewDidLoad");
        gowv2_hook(shell, @selector(viewWillLayoutSubviews),
                   (IMP)gowv2_viewWillLayout, (IMP *)&g_origViewWillLayout,
                   "GowShellVC viewWillLayoutSubviews");
        gowv2_hook(shell, @selector(touchLayout),
                   (IMP)gowv2_touchLayout, NULL,
                   "GowShellVC touchLayout");
        gowv2_hook(shell, @selector(closeTouchEditor),
                   (IMP)gowv2_closeEditor, (IMP *)&g_origCloseEditor,
                   "GowShellVC closeTouchEditor");
        gowv2_hook(shell, @selector(applySettings),
                   (IMP)gowv2_applySettings, (IMP *)&g_origApplySettings,
                   "GowShellVC applySettings");
        gowv2_hook(shell, @selector(setTouchHidden:),
                   (IMP)gowv2_setTouchHidden, (IMP *)&g_origSetTouchHidden,
                   "GowShellVC setTouchHidden:");
        gowv2_hook(shell, @selector(continueTapped),
                   (IMP)gowv2_continue, (IMP *)&g_origContinue,
                   "GowShellVC continueTapped");
    } else {
        gowLog(@"hook MISSING GowShellVC");
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        gowV2Migrate();
        // Shell truncates GOW.log at postFinishLaunch, after the
        // constructor line; re-log so the sent log proves load.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     (int64_t)(2.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            gowLog(@"dylib loaded (post-shell, editorfix2)");
        });
        g_v2poll = [NSTimer scheduledTimerWithTimeInterval:0.5
            repeats:YES block:^(NSTimer *timer) {
            if (gowv2_oldOverlayPresent()) {
                installV2TouchExtras();
                gowv2_oldOverlayPresent();
            }
        }];
    });
}
#endif
