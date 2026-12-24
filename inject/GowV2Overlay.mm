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
static NSString *gowLogPath(void) {
    NSString *docs = NSSearchPathForDirectoriesInDomains(
        NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    return [docs stringByAppendingPathComponent:@"GOW2.log"];
}
static void gowLog(NSString *msg) {
    NSString *line = [NSString stringWithFormat:@"%@ %@\n",
        [NSDate date], msg];
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:gowLogPath()];
    if (!fh) {
        [line writeToFile:gowLogPath() atomically:YES
                 encoding:NSUTF8StringEncoding error:nil];
        return;
    }
    [fh seekToEndOfFile];
    [fh writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
    [fh closeFile];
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
    if ([defs() boolForKey:@"GOW2.touchHidden"]) return NO;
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
    if ([defs() boolForKey:@"GOW2.touchHidden"]) return;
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
    BOOL hidden = [defs() boolForKey:@"GOW2.touchHidden"];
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
    gowLog(@"v2 overlay installed");
    [extras tick];
}


// ---- injection entry ----
static void gowv2_noop_tick(id self, SEL cmd) {}
static NSTimer *g_v2poll = nil;
static BOOL gowv2_oldOverlayPresent(void) {
    Class old = objc_getClass("GowOverlayView");
    if (!old) return NO;
    for (UIScene *s in [UIApplication sharedApplication].connectedScenes) {
        if (![s isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)s).windows) {
            NSMutableArray *stack = [NSMutableArray arrayWithObject:w];
            while (stack.count) {
                UIView *x = stack.lastObject; [stack removeLastObject];
                if ([x isKindOfClass:old]) {
                    x.hidden = YES;
                    x.userInteractionEnabled = NO;
                    return YES;
                }
                [stack addObjectsFromArray:x.subviews];
            }
        }
    }
    return NO;
}
__attribute__((constructor)) static void gowv2_install(void) {
    // Stop the built-in overlay writer: its tick would publish
    // zero buttons over ours every frame.
    Class extras = objc_getClass("GowTouchExtras");
    if (extras) {
        Method m = class_getInstanceMethod(extras, @selector(tick));
        if (m) method_setImplementation(m, (IMP)gowv2_noop_tick);
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        g_v2poll = [NSTimer scheduledTimerWithTimeInterval:0.5
            repeats:YES block:^(NSTimer *timer) {
            if (gowv2_oldOverlayPresent()) {
                installV2TouchExtras();
                // Keep hiding the old overlay; its watchdog is dead
                // but CONTINUE may re-show the view once.
                gowv2_oldOverlayPresent();
            }
        }];
    });
}
#endif
