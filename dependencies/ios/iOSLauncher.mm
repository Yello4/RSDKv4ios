// RSDKv4 iOS port: game library ("launcher") shown before the engine starts.
//
// Layout (Files app > On My iPhone > RSDKv4):
//   Games/<Game Name>/Data.rsdk      game data (or a Data/ folder). Bring your own; nothing is bundled.
//   Games/<Game Name>/saves/         that game's save files
//   Games/<Game Name>/mods/          that game's mods (mods/modconfig.ini, one folder per mod with a mod.ini)
//   Games/<Game Name>/game.json      launcher settings (display name, last played)
//   Games/<Game Name>/icon.png, banner.png, logo.png   custom art picked in the app (optional)
//   Data.rsdk in the Documents root (old layout) still shows up as a game that uses Documents itself.
//
// The library runs in a nested run loop inside SDL_main, before Engine.Init(). Picking a game sets the working
// folder, the save folder and the mods folder, then the engine boots that game. The engine keeps global state for
// the rest of the process, so switching games means closing the app from the app switcher and opening it again.
//
// Optional background music (LauncherMusic.mm) loops the audio file in Documents/Launcher/ while the library is up and is
// stopped and released before the engine starts. No music is bundled.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <MobileCoreServices/MobileCoreServices.h>

#include "SDL.h"

#include <unistd.h>
#include <string>

#include "cocoaHelpers.hpp"
#include "LauncherMusic.h"

#if RETRO_USING_OPENGL
#include <OpenGLES/ES1/glext.h>
#endif

#ifndef RSDK_IOS_PORT_VERSION
#define RSDK_IOS_PORT_VERSION "dev"
#endif

// ---------------------------------------------------------------------------------------------
// paths shared with the engine
// ---------------------------------------------------------------------------------------------

static std::string g_gamePath;
static std::string g_savesPath;
static BOOL g_gameChosen = NO;

static NSString *RLDocumentsDir(void)
{
    NSArray *urls = [[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask];
    if (urls.count)
        return [(NSURL *)urls[0] path];
    return NSTemporaryDirectory();
}

static NSString *RLGamesDir(void) { return [RLDocumentsDir() stringByAppendingPathComponent:@"Games"]; }

const char *iOS_GetGamePath(void)
{
    if (g_gamePath.empty())
        g_gamePath = [RLDocumentsDir() fileSystemRepresentation];
    return g_gamePath.c_str();
}

const char *getDocumentsPath(void)
{
    if (g_savesPath.empty())
        g_savesPath = iOS_GetGamePath();
    return g_savesPath.c_str();
}

#if RETRO_USING_OPENGL
static GLuint g_defaultFramebuffer = 0;

void iOS_CaptureDefaultFramebuffer(void)
{
    GLint fb = 0;
    glGetIntegerv(GL_FRAMEBUFFER_BINDING_OES, &fb);
    g_defaultFramebuffer = (GLuint)fb;
    NSLog(@"[RSDKv4 iOS] default framebuffer: %d", fb);
}

GLuint iOS_DefaultFramebuffer(void) { return g_defaultFramebuffer; }
#endif

// ---------------------------------------------------------------------------------------------
// file helpers
// ---------------------------------------------------------------------------------------------

static BOOL RLIsDir(NSString *path)
{
    BOOL dir = NO;
    return [[NSFileManager defaultManager] fileExistsAtPath:path isDirectory:&dir] && dir;
}

static BOOL RLIsFile(NSString *path)
{
    BOOL dir = NO;
    return [[NSFileManager defaultManager] fileExistsAtPath:path isDirectory:&dir] && !dir;
}

static void RLMakeDir(NSString *path)
{
    [[NSFileManager defaultManager] createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:nil];
}

static NSArray<NSString *> *RLList(NSString *dir)
{
    NSArray *items = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:nil];
    return [items ?: @[] sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
}

// Returns the real name of `name` inside `dir` ignoring case (iOS file systems are case-sensitive), or nil.
static NSString *RLFindNoCase(NSString *dir, NSString *name, BOOL wantDir)
{
    for (NSString *entry in RLList(dir)) {
        if ([entry caseInsensitiveCompare:name] != NSOrderedSame)
            continue;
        NSString *full = [dir stringByAppendingPathComponent:entry];
        if (wantDir ? RLIsDir(full) : RLIsFile(full))
            return entry;
    }
    return nil;
}

static NSArray<NSString *> *RLOtherRSDKFiles(NSString *dir)
{
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *entry in RLList(dir))
        if ([[entry pathExtension] caseInsensitiveCompare:@"rsdk"] == NSOrderedSame && RLIsFile([dir stringByAppendingPathComponent:entry]))
            [out addObject:entry];
    return out;
}

static NSString *RLTrim(NSString *s) { return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]; }

// Makes a game name safe to use as a folder name.
static NSString *RLFolderName(NSString *name)
{
    NSMutableString *out = [NSMutableString string];
    NSCharacterSet *bad  = [NSCharacterSet characterSetWithCharactersInString:@"/\\:*?\"<>|"];
    for (NSUInteger i = 0; i < name.length; ++i) {
        unichar c = [name characterAtIndex:i];
        [out appendString:[bad characterIsMember:c] ? @"-" : [NSString stringWithCharacters:&c length:1]];
    }
    NSString *s = RLTrim(out);
    while ([s hasPrefix:@"."]) s = [s substringFromIndex:1];
    if (s.length > 60)
        s = [s substringToIndex:60];
    return RLTrim(s);
}

// Simple ini reading: key/value pairs of one section ("" = before any [section]), in file order.
static NSArray<NSArray<NSString *> *> *RLReadIni(NSString *path, NSString *section)
{
    NSMutableArray *out = [NSMutableArray array];
    NSString *text      = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    if (!text)
        text = [NSString stringWithContentsOfFile:path encoding:NSISOLatin1StringEncoding error:nil];
    if (!text)
        return out;
    NSString *current = @"";
    for (NSString *raw in [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        NSString *line = RLTrim(raw);
        if (!line.length || [line hasPrefix:@";"] || [line hasPrefix:@"#"])
            continue;
        if ([line hasPrefix:@"["]) {
            NSRange end = [line rangeOfString:@"]"];
            current     = RLTrim(end.location == NSNotFound ? [line substringFromIndex:1] : [line substringWithRange:NSMakeRange(1, end.location - 1)]);
            continue;
        }
        if ([current caseInsensitiveCompare:section] != NSOrderedSame)
            continue;
        NSRange eq = [line rangeOfString:@"="];
        if (eq.location == NSNotFound)
            continue;
        [out addObject:@[ RLTrim([line substringToIndex:eq.location]), RLTrim([line substringFromIndex:eq.location + 1]) ]];
    }
    return out;
}

static BOOL RLIniTrue(NSString *v)
{
    NSString *l = [v lowercaseString];
    return [l isEqualToString:@"true"] || [l isEqualToString:@"1"] || [l isEqualToString:@"yes"] || [l isEqualToString:@"y"];
}

// ---------------------------------------------------------------------------------------------
// mods (same rules as ModAPI.cpp: modconfig.ini order first, then new folders, off by default)
// ---------------------------------------------------------------------------------------------

@interface RLMod : NSObject
@property (nonatomic, copy) NSString *folder;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *author;
@property (nonatomic, copy) NSString *version;
@property (nonatomic, copy) NSString *desc;
@property (nonatomic) BOOL active;
@end
@implementation RLMod
@end

static RLMod *RLLoadMod(NSString *modsDir, NSString *folder, BOOL active)
{
    NSString *dir = [modsDir stringByAppendingPathComponent:folder];
    if (!RLIsDir(dir))
        return nil;
    NSString *ini = RLFindNoCase(dir, @"mod.ini", NO);
    if (!ini)
        return nil;
    RLMod *mod  = [RLMod new];
    mod.folder  = folder;
    mod.name    = folder;
    mod.author  = @"";
    mod.version = @"";
    mod.desc    = @"";
    mod.active  = active;
    for (NSArray<NSString *> *kv in RLReadIni([dir stringByAppendingPathComponent:ini], @"")) {
        NSString *key = [kv[0] lowercaseString];
        if ([key isEqualToString:@"name"] && kv[1].length)
            mod.name = kv[1];
        else if ([key isEqualToString:@"author"])
            mod.author = kv[1];
        else if ([key isEqualToString:@"version"])
            mod.version = kv[1];
        else if ([key isEqualToString:@"description"])
            mod.desc = kv[1];
    }
    return mod;
}

static NSMutableArray<RLMod *> *RLScanMods(NSString *modsDir)
{
    NSMutableArray<RLMod *> *mods = [NSMutableArray array];
    if (!RLIsDir(modsDir))
        return mods;
    NSString *cfg = RLFindNoCase(modsDir, @"modconfig.ini", NO);
    if (cfg) {
        for (NSArray<NSString *> *kv in RLReadIni([modsDir stringByAppendingPathComponent:cfg], @"mods")) {
            RLMod *m = RLLoadMod(modsDir, kv[0], RLIniTrue(kv[1]));
            if (m)
                [mods addObject:m];
        }
    }
    for (NSString *entry in RLList(modsDir)) {
        BOOL known = NO;
        for (RLMod *m in mods)
            if ([m.folder isEqualToString:entry])
                known = YES;
        if (known)
            continue;
        RLMod *m = RLLoadMod(modsDir, entry, NO);
        if (m)
            [mods addObject:m];
    }
    return mods;
}

static void RLSaveModConfig(NSString *modsDir, NSArray<RLMod *> *mods)
{
    RLMakeDir(modsDir);
    NSString *cfg = RLFindNoCase(modsDir, @"modconfig.ini", NO);
    if (cfg && ![cfg isEqualToString:@"modconfig.ini"])
        [[NSFileManager defaultManager] removeItemAtPath:[modsDir stringByAppendingPathComponent:cfg] error:nil];
    NSMutableString *out = [NSMutableString stringWithString:@"[mods]\n"];
    for (RLMod *m in mods) [out appendFormat:@"%@=%@\n", m.folder, m.active ? @"true" : @"false"];
    [out writeToFile:[modsDir stringByAppendingPathComponent:@"modconfig.ini"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

// ---------------------------------------------------------------------------------------------
// game model
// ---------------------------------------------------------------------------------------------

typedef NS_ENUM(NSInteger, RLArtKind) { RLArtIcon = 0, RLArtBanner = 1, RLArtLogo = 2 };

static NSString *RLArtFile(RLArtKind kind)
{
    switch (kind) {
        case RLArtIcon: return @"icon.png";
        case RLArtBanner: return @"banner.png";
        default: return @"logo.png";
    }
}

static NSString *RLArtName(RLArtKind kind)
{
    switch (kind) {
        case RLArtIcon: return @"Icon";
        case RLArtBanner: return @"Banner";
        default: return @"Logo";
    }
}

@interface RLGame : NSObject
@property (nonatomic, copy) NSString *path;       // the game's folder
@property (nonatomic, copy) NSString *folderName; // folder name inside Games/ ("" for the Documents root game)
@property (nonatomic) BOOL isRoot;
@property (nonatomic, strong) NSMutableDictionary *meta;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, UIImage *> *artCache;
@end

@implementation RLGame

- (instancetype)initWithPath:(NSString *)path root:(BOOL)root
{
    if ((self = [super init])) {
        _path       = [path copy];
        _isRoot     = root;
        _folderName = root ? @"" : [[path lastPathComponent] copy];
        _artCache   = [NSMutableDictionary dictionary];
        [self loadMeta];
    }
    return self;
}

- (NSString *)metaPath { return [self.path stringByAppendingPathComponent:@"game.json"]; }

- (void)loadMeta
{
    NSData *data = [NSData dataWithContentsOfFile:[self metaPath]];
    id obj       = data ? [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil] : nil;
    self.meta    = [obj isKindOfClass:[NSDictionary class]] ? [obj mutableCopy] : [NSMutableDictionary dictionary];
}

- (void)saveMeta
{
    self.meta[@"format"] = @1;
    NSData *data         = [NSJSONSerialization dataWithJSONObject:self.meta options:NSJSONWritingPrettyPrinted error:nil];
    [data writeToFile:[self metaPath] atomically:YES];
}

- (NSString *)displayName
{
    NSString *n = [self.meta[@"name"] isKindOfClass:[NSString class]] ? self.meta[@"name"] : nil;
    if (RLTrim(n ?: @"").length)
        return n;
    return self.isRoot ? @"My Game" : self.folderName;
}

- (double)lastPlayed { return [self.meta[@"lastPlayed"] respondsToSelector:@selector(doubleValue)] ? [self.meta[@"lastPlayed"] doubleValue] : 0; }

- (NSString *)dataFileName { return RLFindNoCase(self.path, @"Data.rsdk", NO); }
- (NSString *)dataFolderName { return RLFindNoCase(self.path, @"Data", YES); }

- (NSArray<NSString *> *)otherPacks
{
    NSMutableArray *packs = [RLOtherRSDKFiles(self.path) mutableCopy];
    NSString *data        = [self dataFileName];
    if (data)
        [packs removeObject:data];
    return packs;
}

- (BOOL)playable { return [self dataFileName] || [self dataFolderName] || [self otherPacks].count == 1; }

- (NSString *)modsDir { return [self.path stringByAppendingPathComponent:@"mods"]; }
- (NSString *)savesDir { return [self.path stringByAppendingPathComponent:@"saves"]; }

- (NSString *)statusText
{
    NSArray<RLMod *> *mods = RLScanMods([self modsDir]);
    NSInteger on           = 0;
    for (RLMod *m in mods)
        if (m.active)
            ++on;
    NSString *data = [self dataFileName] ? @"Data.rsdk" : ([self dataFolderName] ? @"Data folder" : nil);
    if (!data && [self otherPacks].count == 1)
        data = [self otherPacks][0];
    if (!data)
        return @"No game data yet - tap to add Data.rsdk";
    NSString *modText = mods.count ? [NSString stringWithFormat:@"%ld/%ld mods on", (long)on, (long)mods.count] : @"No mods";
    return [NSString stringWithFormat:@"%@ · %@", data, modText];
}

- (NSString *)artPath:(RLArtKind)kind { return [self.path stringByAppendingPathComponent:RLArtFile(kind)]; }

- (UIImage *)customArt:(RLArtKind)kind
{
    UIImage *img = self.artCache[@(kind)];
    if (img)
        return img;
    NSString *real = RLFindNoCase(self.path, RLArtFile(kind), NO);
    if (!real)
        return nil;
    img = [UIImage imageWithContentsOfFile:[self.path stringByAppendingPathComponent:real]];
    if (img)
        self.artCache[@(kind)] = img;
    return img;
}

- (void)forgetArt { [self.artCache removeAllObjects]; }

@end

// ---------------------------------------------------------------------------------------------
// generated default art (no copyrighted assets: colours + initials only)
// ---------------------------------------------------------------------------------------------

static unsigned RLHash(NSString *s)
{
    unsigned h = 2166136261u;
    for (NSUInteger i = 0; i < s.length; ++i) h = (h ^ [s characterAtIndex:i]) * 16777619u;
    return h;
}

static UIColor *RLSeedColor(NSString *seed, CGFloat hueShift, CGFloat brightness)
{
    CGFloat hue = fmod((RLHash(seed) % 360) / 360.0 + hueShift + 1.0, 1.0);
    return [UIColor colorWithHue:hue saturation:0.72 brightness:brightness alpha:1.0];
}

static NSString *RLInitials(NSString *name)
{
    NSMutableString *out = [NSMutableString string];
    for (NSString *word in [name componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceCharacterSet]]) {
        if (!word.length)
            continue;
        [out appendString:[[word substringToIndex:1] uppercaseString]];
        if (out.length >= 2)
            break;
    }
    return out.length ? out : @"?";
}

static void RLFillGradient(CGContextRef ctx, CGRect rect, UIColor *a, UIColor *b)
{
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    NSArray *colors       = @[ (__bridge id)a.CGColor, (__bridge id)b.CGColor ];
    CGFloat locs[2]       = { 0, 1 };
    CGGradientRef grad    = CGGradientCreateWithColors(space, (__bridge CFArrayRef)colors, locs);
    CGContextDrawLinearGradient(ctx, grad, rect.origin, CGPointMake(CGRectGetMaxX(rect), CGRectGetMaxY(rect)), 0);
    CGGradientRelease(grad);
    CGColorSpaceRelease(space);
}

static UIImage *RLDefaultBanner(RLGame *game)
{
    CGSize size                 = CGSizeMake(640, 320);
    NSString *seed              = game.folderName.length ? game.folderName : @"root";
    UIGraphicsImageRenderer *r  = [[UIGraphicsImageRenderer alloc] initWithSize:size];
    return [r imageWithActions:^(UIGraphicsImageRendererContext *rc) {
        CGContextRef ctx = rc.CGContext;
        CGRect rect      = CGRectMake(0, 0, size.width, size.height);
        RLFillGradient(ctx, rect, RLSeedColor(seed, 0, 0.55), RLSeedColor(seed, 0.12, 0.25));
        // speed stripes
        CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:1 alpha:0.07].CGColor);
        for (int i = -4; i < 14; ++i) {
            CGFloat x = i * 70;
            CGContextMoveToPoint(ctx, x, size.height);
            CGContextAddLineToPoint(ctx, x + 30, size.height);
            CGContextAddLineToPoint(ctx, x + 30 + 160, 0);
            CGContextAddLineToPoint(ctx, x + 160, 0);
            CGContextClosePath(ctx);
            CGContextFillPath(ctx);
        }
        // big faded initials
        NSString *ini       = RLInitials([game displayName]);
        NSDictionary *attrs = @{
            NSFontAttributeName : [UIFont systemFontOfSize:220 weight:UIFontWeightHeavy],
            NSForegroundColorAttributeName : [UIColor colorWithWhite:1 alpha:0.12],
        };
        CGSize ts = [ini sizeWithAttributes:attrs];
        [ini drawAtPoint:CGPointMake(size.width - ts.width - 24, (size.height - ts.height) / 2) withAttributes:attrs];
    }];
}

static UIImage *RLDefaultIcon(RLGame *game)
{
    CGSize size                = CGSizeMake(256, 256);
    NSString *seed             = game.folderName.length ? game.folderName : @"root";
    UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:size];
    return [r imageWithActions:^(UIGraphicsImageRendererContext *rc) {
        CGRect rect = CGRectMake(0, 0, size.width, size.height);
        RLFillGradient(rc.CGContext, rect, RLSeedColor(seed, 0.5, 0.85), RLSeedColor(seed, 0.62, 0.45));
        NSString *ini       = RLInitials([game displayName]);
        NSDictionary *attrs = @{
            NSFontAttributeName : [UIFont systemFontOfSize:ini.length > 1 ? 110 : 140 weight:UIFontWeightBlack],
            NSForegroundColorAttributeName : [UIColor whiteColor],
        };
        CGSize ts = [ini sizeWithAttributes:attrs];
        [ini drawAtPoint:CGPointMake((size.width - ts.width) / 2, (size.height - ts.height) / 2) withAttributes:attrs];
    }];
}

static UIImage *RLScaled(UIImage *img, CGSize maxSize, BOOL squareCrop)
{
    if (!img)
        return nil;
    CGSize src = img.size;
    if (src.width <= 0 || src.height <= 0)
        return nil;
    CGRect draw;
    CGSize out;
    if (squareCrop) {
        CGFloat side  = MIN(maxSize.width, maxSize.height);
        out           = CGSizeMake(side, side);
        CGFloat scale = MAX(side / src.width, side / src.height);
        CGSize s      = CGSizeMake(src.width * scale, src.height * scale);
        draw          = CGRectMake((side - s.width) / 2, (side - s.height) / 2, s.width, s.height);
    }
    else {
        CGFloat scale = MIN(1.0, MIN(maxSize.width / src.width, maxSize.height / src.height));
        out           = CGSizeMake(floor(src.width * scale), floor(src.height * scale));
        draw          = CGRectMake(0, 0, out.width, out.height);
    }
    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat defaultFormat];
    fmt.scale                          = 1;
    fmt.opaque                         = NO;
    UIGraphicsImageRenderer *r         = [[UIGraphicsImageRenderer alloc] initWithSize:out format:fmt];
    return [r imageWithActions:^(UIGraphicsImageRendererContext *rc) { [img drawInRect:draw]; }];
}

// ---------------------------------------------------------------------------------------------
// library scan
// ---------------------------------------------------------------------------------------------

static NSArray<RLGame *> *RLScanGames(void)
{
    NSMutableArray<RLGame *> *games = [NSMutableArray array];
    NSString *gamesDir              = RLGamesDir();
    RLMakeDir(gamesDir);

    for (NSString *entry in RLList(gamesDir)) {
        if ([entry hasPrefix:@"."])
            continue;
        NSString *full = [gamesDir stringByAppendingPathComponent:entry];
        if (RLIsDir(full))
            [games addObject:[[RLGame alloc] initWithPath:full root:NO]];
    }

    // backward compatible: Data.rsdk (or a Data folder) straight in Documents
    NSString *docs = RLDocumentsDir();
    if (RLFindNoCase(docs, @"Data.rsdk", NO) || RLFindNoCase(docs, @"Data", YES) || RLOtherRSDKFiles(docs).count == 1)
        [games addObject:[[RLGame alloc] initWithPath:docs root:YES]];

    [games sortUsingComparator:^NSComparisonResult(RLGame *a, RLGame *b) {
        if ([a lastPlayed] != [b lastPlayed])
            return [a lastPlayed] > [b lastPlayed] ? NSOrderedAscending : NSOrderedDescending;
        return [[a displayName] localizedCaseInsensitiveCompare:[b displayName]];
    }];
    return games;
}

static void RLWriteHelpFile(void)
{
    NSString *text = @"RSDKv4 for iOS - game library\n\n"
                     @"Each game gets its own folder in Games (Files app > On My iPhone > RSDKv4 > Games):\n"
                     @"  Games/Sonic 1/Data.rsdk\n"
                     @"  Games/Sonic 2/Data.rsdk\n"
                     @"Use the Data.rsdk from your own copy of the game (a Data folder also works). No game data comes with the app.\n\n"
                     @"Inside each game folder the app keeps:\n"
                     @"  saves/       that game's save files\n"
                     @"  mods/        that game's mods, one folder per mod with a mod.ini (turn them on in the app: ... > Mods)\n"
                     @"  settings.ini, log.txt\n"
                     @"  game.json, icon.png, banner.png, logo.png   (name and art you set in the app)\n\n"
                     @"A Data.rsdk placed straight in this folder (the old layout) still shows up as a game.\n\n"
                     @"To switch games after one has started, close RSDKv4 from the app switcher and open it again.\n\n"
                     @"Launcher music:\n"
                     @"  The library can loop your own background music. Tap the music button (top left) in the library:\n"
                     @"  Choose Music (pick a file from Files), Music on/off, Volume, Remove Music.\n"
                     @"  Or put one audio file in the Launcher folder here (.ogg, .mp3, .m4a or .wav, e.g. Main Menu.ogg).\n"
                     @"  A file named music.ogg / music.mp3 / music.m4a wins if there are several. No music comes with the app.\n"
                     @"  It stops as soon as a game starts. The silent switch mutes it.\n";
    [text writeToFile:[RLDocumentsDir() stringByAppendingPathComponent:@"HOW TO USE.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

// ---------------------------------------------------------------------------------------------
// UI
// ---------------------------------------------------------------------------------------------

static void RLAnchorPopover(UIViewController *vc, UIView *source)
{
    UIPopoverPresentationController *pop = vc.popoverPresentationController;
    if (pop && source) {
        pop.sourceView = source;
        pop.sourceRect = source.bounds;
    }
}

@interface RLNavController : UINavigationController
@end
@implementation RLNavController
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskLandscape; }
- (BOOL)prefersStatusBarHidden { return YES; }
- (BOOL)prefersHomeIndicatorAutoHidden { return YES; }
@end

// ---- game card ----

@interface RLGameCell : UICollectionViewCell
@property (nonatomic, strong) UIImageView *bannerView;
@property (nonatomic, strong) UIImageView *logoView;
@property (nonatomic, strong) UILabel *bannerTitle;
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *nameLabel;
@property (nonatomic, strong) UILabel *detailLabel;
@property (nonatomic, strong) UIButton *moreButton;
@property (nonatomic, strong) UILabel *badge;
@end

@implementation RLGameCell

- (instancetype)initWithFrame:(CGRect)frame
{
    if ((self = [super initWithFrame:frame])) {
        self.contentView.backgroundColor    = [UIColor colorWithWhite:0.14 alpha:1];
        self.contentView.layer.cornerRadius = 14;
        self.contentView.clipsToBounds      = YES;

        _bannerView               = [UIImageView new];
        _bannerView.contentMode   = UIViewContentModeScaleAspectFill;
        _bannerView.clipsToBounds = YES;
        [self.contentView addSubview:_bannerView];

        _logoView             = [UIImageView new];
        _logoView.contentMode = UIViewContentModeScaleAspectFit;
        [self.contentView addSubview:_logoView];

        _bannerTitle                           = [UILabel new];
        _bannerTitle.font                      = [UIFont systemFontOfSize:26 weight:UIFontWeightHeavy];
        _bannerTitle.textColor                 = [UIColor whiteColor];
        _bannerTitle.textAlignment             = NSTextAlignmentCenter;
        _bannerTitle.numberOfLines             = 2;
        _bannerTitle.adjustsFontSizeToFitWidth = YES;
        _bannerTitle.minimumScaleFactor        = 0.5;
        _bannerTitle.layer.shadowColor         = [UIColor blackColor].CGColor;
        _bannerTitle.layer.shadowOpacity       = 0.6;
        _bannerTitle.layer.shadowRadius        = 4;
        _bannerTitle.layer.shadowOffset        = CGSizeMake(0, 2);
        [self.contentView addSubview:_bannerTitle];

        _iconView                    = [UIImageView new];
        _iconView.contentMode        = UIViewContentModeScaleAspectFill;
        _iconView.clipsToBounds      = YES;
        _iconView.layer.cornerRadius = 12;
        _iconView.layer.borderWidth  = 2;
        _iconView.layer.borderColor  = [UIColor colorWithWhite:0.14 alpha:1].CGColor;
        [self.contentView addSubview:_iconView];

        _nameLabel           = [UILabel new];
        _nameLabel.font      = [UIFont systemFontOfSize:17 weight:UIFontWeightBold];
        _nameLabel.textColor = [UIColor whiteColor];
        [self.contentView addSubview:_nameLabel];

        _detailLabel           = [UILabel new];
        _detailLabel.font      = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
        _detailLabel.textColor = [UIColor colorWithWhite:0.7 alpha:1];
        [self.contentView addSubview:_detailLabel];

        _moreButton = [UIButton buttonWithType:UIButtonTypeSystem];
        [_moreButton setTitle:@"•••" forState:UIControlStateNormal];
        _moreButton.titleLabel.font    = [UIFont systemFontOfSize:15 weight:UIFontWeightBold];
        _moreButton.tintColor          = [UIColor whiteColor];
        _moreButton.backgroundColor    = [UIColor colorWithWhite:0 alpha:0.45];
        _moreButton.layer.cornerRadius = 15;
        [self.contentView addSubview:_moreButton];

        _badge                    = [UILabel new];
        _badge.font               = [UIFont systemFontOfSize:11 weight:UIFontWeightBold];
        _badge.textColor          = [UIColor whiteColor];
        _badge.backgroundColor    = [UIColor colorWithRed:0.85 green:0.35 blue:0.2 alpha:0.95];
        _badge.textAlignment      = NSTextAlignmentCenter;
        _badge.layer.cornerRadius = 9;
        _badge.clipsToBounds      = YES;
        _badge.text               = @"NO DATA";
        [self.contentView addSubview:_badge];
    }
    return self;
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    CGFloat w            = self.contentView.bounds.size.width;
    CGFloat bannerH      = floor(w * 0.5);
    self.bannerView.frame = CGRectMake(0, 0, w, bannerH);
    self.logoView.frame   = CGRectInset(CGRectMake(0, 0, w, bannerH), w * 0.12, bannerH * 0.14);
    self.bannerTitle.frame = CGRectInset(CGRectMake(0, 0, w, bannerH), 16, 16);
    CGFloat icon          = 58;
    self.iconView.frame   = CGRectMake(14, bannerH - icon / 2, icon, icon);
    CGFloat textX         = 14 + icon + 10;
    self.nameLabel.frame  = CGRectMake(textX, bannerH + 6, w - textX - 10, 22);
    self.detailLabel.frame = CGRectMake(14, bannerH + icon / 2 + 8, w - 28, 18);
    self.moreButton.frame  = CGRectMake(w - 30 - 10, 10, 30, 30);
    self.badge.frame       = CGRectMake(10, 10, 72, 18);
}

- (void)setHighlighted:(BOOL)highlighted
{
    [super setHighlighted:highlighted];
    [UIView animateWithDuration:0.12
                     animations:^{ self.transform = highlighted ? CGAffineTransformMakeScale(0.97, 0.97) : CGAffineTransformIdentity; }];
}

- (void)showGame:(RLGame *)game
{
    UIImage *banner        = [game customArt:RLArtBanner];
    self.bannerView.image  = banner ?: RLDefaultBanner(game);
    UIImage *logo          = [game customArt:RLArtLogo];
    self.logoView.image    = logo;
    self.logoView.hidden   = logo == nil;
    self.bannerTitle.text  = [game displayName];
    self.bannerTitle.hidden = logo != nil;
    self.iconView.image    = [game customArt:RLArtIcon] ?: RLDefaultIcon(game);
    self.nameLabel.text    = [game displayName];
    self.detailLabel.text  = [game statusText];
    self.badge.hidden      = [game playable];
}

@end

// ---- mod manager ----

@interface RLModsViewController : UITableViewController
@property (nonatomic, strong) RLGame *game;
@property (nonatomic, strong) NSMutableArray<RLMod *> *mods;
@end

@implementation RLModsViewController

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title                             = [NSString stringWithFormat:@"Mods · %@", [self.game displayName]];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                                                           target:self
                                                                                           action:@selector(done)];
    self.navigationItem.leftBarButtonItem  = [[UIBarButtonItem alloc] initWithTitle:@"All off"
                                                                             style:UIBarButtonItemStylePlain
                                                                            target:self
                                                                            action:@selector(allOff)];
    RLMakeDir([self.game modsDir]);
    self.mods = RLScanMods([self.game modsDir]);
}

- (void)done { [self dismissViewControllerAnimated:YES completion:nil]; }

- (void)allOff
{
    for (RLMod *m in self.mods) m.active = NO;
    RLSaveModConfig([self.game modsDir], self.mods);
    [self.tableView reloadData];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return (NSInteger)self.mods.count; }

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    NSString *where = self.game.isRoot ? @"RSDKv4 > mods" : [NSString stringWithFormat:@"RSDKv4 > Games > %@ > mods", self.game.folderName];
    if (!self.mods.count)
        return [NSString stringWithFormat:@"No mods for this game yet.\n\nIn the Files app, put each mod in its own folder in %@ "
                                          @"(the mod folder needs a mod.ini). They only apply to this game.",
                                          where];
    return [NSString stringWithFormat:@"Mods live in Files > %@ and only apply to this game. Changes take effect the next time this game "
                                      @"starts. Mods load in this order; scripted mods may also need the decompiled Scripts folder.",
                                      where];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"mod"];
    if (!cell) {
        cell                = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"mod"];
        UISwitch *sw        = [UISwitch new];
        [sw addTarget:self action:@selector(toggled:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView  = sw;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    }
    RLMod *m                       = self.mods[indexPath.row];
    cell.textLabel.text            = m.name;
    NSMutableArray *bits           = [NSMutableArray array];
    if (m.version.length)
        [bits addObject:[@"v" stringByAppendingString:m.version]];
    if (m.author.length)
        [bits addObject:[@"by " stringByAppendingString:m.author]];
    [bits addObject:[NSString stringWithFormat:@"mods/%@", m.folder]];
    cell.detailTextLabel.text      = [bits componentsJoinedByString:@" · "];
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    UISwitch *sw                   = (UISwitch *)cell.accessoryView;
    sw.on                          = m.active;
    sw.tag                         = indexPath.row;
    return cell;
}

- (void)toggled:(UISwitch *)sw
{
    if (sw.tag < 0 || sw.tag >= (NSInteger)self.mods.count)
        return;
    self.mods[sw.tag].active = sw.on;
    RLSaveModConfig([self.game modsDir], self.mods);
}

@end

// ---- library ----

@interface RLLibraryViewController : UIViewController <UICollectionViewDataSource, UICollectionViewDelegateFlowLayout,
                                                        UIImagePickerControllerDelegate, UINavigationControllerDelegate,
                                                        UIDocumentPickerDelegate>
@property (nonatomic, strong) UICollectionView *collection;
@property (nonatomic, strong) UILabel *emptyLabel;
@property (nonatomic, strong) UILabel *footerLabel;
@property (nonatomic, strong) NSArray<RLGame *> *games;
@property (nonatomic, strong) RLGame *pendingGame;
@property (nonatomic) NSInteger pendingKind; // RLArtKind, or -1 = importing game data
@property (nonatomic) CGFloat lastLayoutWidth;
@property (nonatomic, copy) void (^onChoose)(RLGame *game);
@end

@implementation RLLibraryViewController

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title                = @"Library";
    self.view.backgroundColor = [UIColor colorWithWhite:0.07 alpha:1];

    UICollectionViewFlowLayout *layout = [UICollectionViewFlowLayout new];
    layout.minimumInteritemSpacing     = 16;
    layout.minimumLineSpacing          = 18;
    layout.sectionInset                = UIEdgeInsetsMake(16, 20, 50, 20);
    self.collection                    = [[UICollectionView alloc] initWithFrame:self.view.bounds collectionViewLayout:layout];
    self.collection.backgroundColor    = [UIColor clearColor];
    self.collection.autoresizingMask   = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.collection.dataSource         = self;
    self.collection.delegate           = self;
    self.collection.alwaysBounceVertical = YES;
    [self.collection registerClass:[RLGameCell class] forCellWithReuseIdentifier:@"game"];
    [self.view addSubview:self.collection];

    self.emptyLabel               = [UILabel new];
    self.emptyLabel.numberOfLines = 0;
    self.emptyLabel.textAlignment = NSTextAlignmentCenter;
    self.emptyLabel.textColor     = [UIColor colorWithWhite:0.8 alpha:1];
    self.emptyLabel.font          = [UIFont systemFontOfSize:16];
    self.emptyLabel.text          = @"No games yet.\n\nTap + to add one and import its Data.rsdk,\nor in the Files app make a folder in\n"
                                    @"On My iPhone > RSDKv4 > Games > (game name)\nand put that game's Data.rsdk in it.";
    [self.view addSubview:self.emptyLabel];

    self.footerLabel               = [UILabel new];
    self.footerLabel.font          = [UIFont systemFontOfSize:11];
    self.footerLabel.textColor     = [UIColor colorWithWhite:0.55 alpha:1];
    self.footerLabel.textAlignment = NSTextAlignmentCenter;
    self.footerLabel.text = @"Tap a game to play · ••• to rename, change art or manage mods · To switch games later, close RSDKv4 from the app "
                            @"switcher and reopen it · v" RSDK_IOS_PORT_VERSION;
    self.footerLabel.adjustsFontSizeToFitWidth = YES;
    self.footerLabel.minimumScaleFactor        = 0.6;
    [self.view addSubview:self.footerLabel];

    UIBarButtonItem *add     = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd target:self action:@selector(addGame:)];
    UIBarButtonItem *refresh = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh target:self action:@selector(reload)];
    self.navigationItem.rightBarButtonItems = @[ add, refresh ];
    UIBarButtonItem *help  = [[UIBarButtonItem alloc] initWithTitle:@"Help" style:UIBarButtonItemStylePlain target:self action:@selector(help)];
    UIBarButtonItem *music = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"music.note"]
                                                              style:UIBarButtonItemStylePlain
                                                             target:self
                                                             action:@selector(openMusic)];
    self.navigationItem.leftBarButtonItems = @[ help, music ];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(reload)
                                                 name:UIApplicationWillEnterForegroundNotification
                                               object:nil];
    [self reload];
}

- (void)dealloc { [[NSNotificationCenter defaultCenter] removeObserver:self]; }

- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    CGRect b              = self.view.bounds;
    UIEdgeInsets safe     = self.view.safeAreaInsets;
    self.emptyLabel.frame = CGRectInset(UIEdgeInsetsInsetRect(b, safe), 30, 30);
    self.footerLabel.frame = CGRectMake(safe.left + 10, b.size.height - safe.bottom - 22, b.size.width - safe.left - safe.right - 20, 18);
    if (self.lastLayoutWidth != b.size.width) {
        self.lastLayoutWidth = b.size.width;
        [self.collection.collectionViewLayout invalidateLayout];
    }
}

- (void)reload
{
    self.games             = RLScanGames();
    self.emptyLabel.hidden = self.games.count > 0;
    [self.collection reloadData];
}

// collection

- (NSInteger)collectionView:(UICollectionView *)collectionView numberOfItemsInSection:(NSInteger)section { return (NSInteger)self.games.count; }

- (UICollectionViewCell *)collectionView:(UICollectionView *)collectionView cellForItemAtIndexPath:(NSIndexPath *)indexPath
{
    RLGameCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"game" forIndexPath:indexPath];
    [cell showGame:self.games[indexPath.item]];
    cell.moreButton.tag = indexPath.item;
    [cell.moreButton removeTarget:nil action:NULL forControlEvents:UIControlEventTouchUpInside];
    [cell.moreButton addTarget:self action:@selector(moreTapped:) forControlEvents:UIControlEventTouchUpInside];
    return cell;
}

- (CGSize)collectionView:(UICollectionView *)collectionView
                  layout:(UICollectionViewLayout *)layout
  sizeForItemAtIndexPath:(NSIndexPath *)indexPath
{
    UIEdgeInsets safe = collectionView.safeAreaInsets;
    CGFloat avail     = collectionView.bounds.size.width - safe.left - safe.right - 40;
    NSInteger cols    = MAX(1, (NSInteger)floor((avail + 16) / (280 + 16)));
    CGFloat w         = MAX(120.0, floor((avail - 16 * (cols - 1)) / cols));
    return CGSizeMake(w, floor(w * 0.5) + 66);
}

- (void)collectionView:(UICollectionView *)collectionView didSelectItemAtIndexPath:(NSIndexPath *)indexPath
{
    [self play:self.games[indexPath.item] from:[collectionView cellForItemAtIndexPath:indexPath]];
}

// actions

- (void)play:(RLGame *)game from:(UIView *)source
{
    if (![game playable]) {
        NSString *where = game.isRoot ? @"On My iPhone > RSDKv4" : [NSString stringWithFormat:@"On My iPhone > RSDKv4 > Games > %@", game.folderName];
        UIAlertController *a =
            [UIAlertController alertControllerWithTitle:@"No game data"
                                                message:[NSString stringWithFormat:@"Import the Data.rsdk from your own copy of this game, or put it "
                                                                                   @"in Files > %@ (a Data folder also works).",
                                                                                   where]
                                         preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"Import Data.rsdk…"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *x) { [self importDataFor:game]; }]];
        [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:a animated:YES completion:nil];
        return;
    }

    // a lone pack with another name becomes Data.rsdk (the engine looks for Data.rsdk)
    if (![game dataFileName] && ![game dataFolderName] && [game otherPacks].count == 1) {
        NSString *pack = [game otherPacks][0];
        [[NSFileManager defaultManager] moveItemAtPath:[game.path stringByAppendingPathComponent:pack]
                                                toPath:[game.path stringByAppendingPathComponent:@"Data.rsdk"]
                                                 error:nil];
    }
    else if ([game dataFileName] && ![[game dataFileName] isEqualToString:@"Data.rsdk"]) {
        [[NSFileManager defaultManager] moveItemAtPath:[game.path stringByAppendingPathComponent:[game dataFileName]]
                                                toPath:[game.path stringByAppendingPathComponent:@"Data.rsdk"]
                                                 error:nil];
    }

    game.meta[@"lastPlayed"] = @([[NSDate date] timeIntervalSince1970]);
    [game saveMeta];
    if (self.onChoose)
        self.onChoose(game);
}

- (void)moreTapped:(UIButton *)sender
{
    if (sender.tag < 0 || sender.tag >= (NSInteger)self.games.count)
        return;
    RLGame *game = self.games[sender.tag];

    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:[game displayName]
                                                                   message:game.isRoot ? @"Uses the Data.rsdk in the RSDKv4 folder (classic layout)"
                                                                                       : [@"Games/" stringByAppendingString:game.folderName]
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Play" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) { [self play:game from:sender]; }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Rename" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) { [self renameGame:game]; }]];
    for (NSInteger k = RLArtIcon; k <= RLArtLogo; ++k) {
        [sheet addAction:[UIAlertAction actionWithTitle:[NSString stringWithFormat:@"Change %@…", RLArtName((RLArtKind)k)]
                                                  style:UIAlertActionStyleDefault
                                                handler:^(UIAlertAction *x) { [self chooseArt:(RLArtKind)k forGame:game from:sender]; }]];
    }
    NSArray<RLMod *> *mods = RLScanMods([game modsDir]);
    [sheet addAction:[UIAlertAction actionWithTitle:[NSString stringWithFormat:@"Mods (%lu)…", (unsigned long)mods.count]
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *x) { [self showMods:game]; }]];
    [sheet addAction:[UIAlertAction actionWithTitle:[game playable] ? @"Replace Data.rsdk…" : @"Import Data.rsdk…"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *x) { [self importDataFor:game]; }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Reset Artwork"
                                              style:UIAlertActionStyleDestructive
                                            handler:^(UIAlertAction *x) {
                                                for (NSInteger k = RLArtIcon; k <= RLArtLogo; ++k)
                                                    [[NSFileManager defaultManager] removeItemAtPath:[game artPath:(RLArtKind)k] error:nil];
                                                [game forgetArt];
                                                [self reload];
                                            }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    RLAnchorPopover(sheet, sender);
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)renameGame:(RLGame *)game
{
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Rename"
                                                               message:@"The name shown in the library. The folder in Files keeps its name."
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.text                    = [game displayName];
        tf.clearButtonMode         = UITextFieldViewModeWhileEditing;
        tf.autocapitalizationType  = UITextAutocapitalizationTypeWords;
    }];
    [a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [a addAction:[UIAlertAction actionWithTitle:@"Save"
                                          style:UIAlertActionStyleDefault
                                        handler:^(UIAlertAction *x) {
                                            NSString *name = RLTrim(a.textFields.firstObject.text ?: @"");
                                            if (name.length)
                                                game.meta[@"name"] = name;
                                            else
                                                [game.meta removeObjectForKey:@"name"];
                                            [game saveMeta];
                                            [self reload];
                                        }]];
    [self presentViewController:a animated:YES completion:nil];
}

- (void)chooseArt:(RLArtKind)kind forGame:(RLGame *)game from:(UIView *)source
{
    NSString *hint = kind == RLArtIcon ? @"Square pictures work best." : (kind == RLArtBanner ? @"Wide pictures work best." : @"A PNG with a transparent background works best.");
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"%@ for %@", RLArtName(kind), [game displayName]]
                                                                   message:hint
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Choose from Photos"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *x) {
                                                self.pendingGame = game;
                                                self.pendingKind = kind;
                                                if (![UIImagePickerController isSourceTypeAvailable:UIImagePickerControllerSourceTypePhotoLibrary])
                                                    return;
                                                UIImagePickerController *picker = [UIImagePickerController new];
                                                picker.sourceType               = UIImagePickerControllerSourceTypePhotoLibrary;
                                                picker.allowsEditing            = kind == RLArtIcon;
                                                picker.delegate                 = self;
                                                picker.modalPresentationStyle   = UIModalPresentationPopover;
                                                RLAnchorPopover(picker, source);
                                                [self presentViewController:picker animated:YES completion:nil];
                                            }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Choose from Files"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *x) {
                                                self.pendingGame = game;
                                                self.pendingKind = kind;
                                                UIDocumentPickerViewController *dp =
                                                    [[UIDocumentPickerViewController alloc] initWithDocumentTypes:@[ (__bridge NSString *)kUTTypeImage ]
                                                                                                           inMode:UIDocumentPickerModeImport];
                                                dp.delegate = self;
                                                [self presentViewController:dp animated:YES completion:nil];
                                            }]];
    if ([game customArt:kind]) {
        [sheet addAction:[UIAlertAction actionWithTitle:@"Use Default"
                                                  style:UIAlertActionStyleDestructive
                                                handler:^(UIAlertAction *x) {
                                                    [[NSFileManager defaultManager] removeItemAtPath:[game artPath:kind] error:nil];
                                                    [game forgetArt];
                                                    [self reload];
                                                }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    RLAnchorPopover(sheet, source);
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)storeArt:(UIImage *)image
{
    RLGame *game = self.pendingGame;
    if (!game || !image || self.pendingKind < 0)
        return;
    RLArtKind kind = (RLArtKind)self.pendingKind;
    UIImage *out   = nil;
    if (kind == RLArtIcon)
        out = RLScaled(image, CGSizeMake(512, 512), YES);
    else if (kind == RLArtBanner)
        out = RLScaled(image, CGSizeMake(1280, 720), NO);
    else
        out = RLScaled(image, CGSizeMake(1024, 512), NO);
    NSData *png = out ? UIImagePNGRepresentation(out) : nil;
    if (!png) {
        [self toast:@"Couldn't read that picture."];
        return;
    }
    // remove a differently-cased copy so only one file is used
    NSString *existing = RLFindNoCase(game.path, RLArtFile(kind), NO);
    if (existing && ![existing isEqualToString:RLArtFile(kind)])
        [[NSFileManager defaultManager] removeItemAtPath:[game.path stringByAppendingPathComponent:existing] error:nil];
    [png writeToFile:[game artPath:kind] atomically:YES];
    [game forgetArt];
    [self reload];
}

- (void)imagePickerController:(UIImagePickerController *)picker didFinishPickingMediaWithInfo:(NSDictionary<UIImagePickerControllerInfoKey, id> *)info
{
    UIImage *img = info[UIImagePickerControllerEditedImage] ?: info[UIImagePickerControllerOriginalImage];
    [picker dismissViewControllerAnimated:YES completion:^{ [self storeArt:img]; }];
}

- (void)imagePickerControllerDidCancel:(UIImagePickerController *)picker { [picker dismissViewControllerAnimated:YES completion:nil]; }

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls
{
    NSURL *url = urls.firstObject;
    if (!url)
        return;
    BOOL scoped = [url startAccessingSecurityScopedResource];

    if (self.pendingKind < 0) { // game data
        RLGame *game = self.pendingGame;
        if (game) {
            NSString *dest = [game.path stringByAppendingPathComponent:@"Data.rsdk"];
            NSString *old  = [game dataFileName];
            if (old)
                [[NSFileManager defaultManager] removeItemAtPath:[game.path stringByAppendingPathComponent:old] error:nil];
            NSError *err = nil;
            BOOL ok      = [[NSFileManager defaultManager] moveItemAtURL:url toURL:[NSURL fileURLWithPath:dest] error:&err];
            if (!ok)
                ok = [[NSFileManager defaultManager] copyItemAtURL:url toURL:[NSURL fileURLWithPath:dest] error:&err];
            [self toast:ok ? [NSString stringWithFormat:@"Added Data.rsdk to %@.", [game displayName]]
                           : [NSString stringWithFormat:@"Couldn't copy that file: %@", err.localizedDescription ?: @"unknown error"]];
        }
    }
    else {
        [self storeArt:[UIImage imageWithContentsOfFile:url.path]];
    }

    if (scoped)
        [url stopAccessingSecurityScopedResource];
    [self reload];
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {}

- (void)importDataFor:(RLGame *)game
{
    self.pendingGame                   = game;
    self.pendingKind                   = -1;
    UIDocumentPickerViewController *dp = [[UIDocumentPickerViewController alloc] initWithDocumentTypes:@[ (__bridge NSString *)kUTTypeItem, (__bridge NSString *)kUTTypeData ]
                                                                                                inMode:UIDocumentPickerModeImport];
    dp.delegate                        = self;
    [self presentViewController:dp animated:YES completion:nil];
}

- (void)showMods:(RLGame *)game
{
    RLModsViewController *mods = [[RLModsViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    mods.game                  = game;
    RLNavController *nav       = [[RLNavController alloc] initWithRootViewController:mods];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    [self presentViewController:nav
                       animated:YES
                     completion:nil];
    // refresh the card counts when the sheet goes away
    __weak RLLibraryViewController *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [weakSelf reload]; });
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    [self reload];
}

- (void)addGame:(UIBarButtonItem *)sender
{
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Add a game"
                                                               message:@"Name it (for example Sonic 1). A folder with this name is made in "
                                                                       @"RSDKv4 > Games for its Data.rsdk, saves and mods."
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder            = @"Game name";
        tf.autocapitalizationType = UITextAutocapitalizationTypeWords;
    }];
    [a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [a addAction:[UIAlertAction actionWithTitle:@"Add"
                                          style:UIAlertActionStyleDefault
                                        handler:^(UIAlertAction *x) {
                                            NSString *name   = RLTrim(a.textFields.firstObject.text ?: @"");
                                            NSString *folder = RLFolderName(name);
                                            if (!folder.length) {
                                                [self toast:@"Give the game a name first."];
                                                return;
                                            }
                                            NSString *path = [RLGamesDir() stringByAppendingPathComponent:folder];
                                            BOOL existed   = RLIsDir(path);
                                            RLMakeDir(path);
                                            RLMakeDir([path stringByAppendingPathComponent:@"saves"]);
                                            RLMakeDir([path stringByAppendingPathComponent:@"mods"]);
                                            RLGame *game = [[RLGame alloc] initWithPath:path root:NO];
                                            if (!existed) {
                                                game.meta[@"name"] = name;
                                                [game saveMeta];
                                            }
                                            [self reload];
                                            if (![game playable])
                                                [self importDataFor:game];
                                        }]];
    [self presentViewController:a animated:YES completion:nil];
}

- (void)openMusic
{
    [self.navigationController pushViewController:LauncherMusic_NewSettingsController() animated:YES];
}

- (void)help
{
    UIAlertController *a = [UIAlertController
        alertControllerWithTitle:@"RSDKv4 library"
                         message:@"Each game has its own folder in the Files app: On My iPhone > RSDKv4 > Games > (game name), with that "
                                 @"game's Data.rsdk (or Data folder). Its saves go in saves/ and its mods in mods/ inside the same folder.\n\n"
                                 @"Use ••• on a game to rename it, pick an icon, banner or logo from Photos or Files, or turn its mods on and "
                                 @"off.\n\nTo switch games after one has started, close RSDKv4 from the app switcher and open it again.\n\n"
                                 @"Music button (♪): loop your own track in the library. Choose Music, turn it on or off, set the volume or "
                                 @"remove it. It plays the audio file in RSDKv4 > Launcher (.ogg, .mp3, .m4a or .wav) and stops when a game "
                                 @"starts.\n\n"
                                 @"No game data comes with this app; use files from games you own."
                  preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}

- (void)toast:(NSString *)text
{
    UIAlertController *a = [UIAlertController alertControllerWithTitle:nil message:text preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
    UIViewController *top = self;
    while (top.presentedViewController) top = top.presentedViewController;
    [top presentViewController:a animated:YES completion:nil];
}

@end

// ---------------------------------------------------------------------------------------------
// entry point (called from main.cpp before Engine.Init)
// ---------------------------------------------------------------------------------------------

bool iOS_PrepareLaunch(void)
{
    __block RLGame *chosen = nil;
    UIWindow *window       = nil;

    @autoreleasepool {
        NSString *docs = RLDocumentsDir();
        RLMakeDir(docs);
        RLMakeDir(RLGamesDir());
        RLWriteHelpFile();

        RLLibraryViewController *library = [RLLibraryViewController new];
        library.onChoose                 = ^(RLGame *game) {
            chosen       = game;
            g_gameChosen = YES;
        };

        RLNavController *nav                          = [[RLNavController alloc] initWithRootViewController:library];
        nav.navigationBar.prefersLargeTitles          = NO;
        nav.navigationBar.barStyle                    = UIBarStyleBlack;
        nav.navigationBar.tintColor                   = [UIColor whiteColor];
        nav.navigationBar.titleTextAttributes         = @{ NSForegroundColorAttributeName : [UIColor whiteColor] };

        window                             = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
        window.overrideUserInterfaceStyle  = UIUserInterfaceStyleDark;
        window.backgroundColor             = [UIColor blackColor];
        window.windowLevel                 = UIWindowLevelNormal + 1; // above SDL's launch screen window
        window.rootViewController          = nav;
        [window makeKeyAndVisible];
        LauncherMusic_Start(docs); // optional music from Documents/Launcher, none bundled
    }

    // Run UIKit until a game is picked (SDL's message boxes use the same nested run loop)
    while (!g_gameChosen) {
        @autoreleasepool {
            [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.25]];
        }
    }

    @autoreleasepool {
        LauncherMusic_Stop(); // release the music player before the engine opens SDL audio

        NSString *gamePath  = chosen.path;
        NSString *savesPath = [chosen savesDir];
        RLMakeDir(savesPath);
        RLMakeDir([chosen modsDir]);

        g_gamePath  = [gamePath fileSystemRepresentation];
        g_savesPath = [savesPath fileSystemRepresentation];
        chdir(g_gamePath.c_str());

        NSString *log    = [gamePath stringByAppendingPathComponent:@"log.txt"];
        NSString *oldLog = [gamePath stringByAppendingPathComponent:@"log-previous.txt"];
        if (RLIsFile(log)) {
            [[NSFileManager defaultManager] removeItemAtPath:oldLog error:nil];
            [[NSFileManager defaultManager] moveItemAtPath:log toPath:oldLog error:nil];
        }

        NSLog(@"[RSDKv4 iOS] launching '%@' from %@ (saves: %@)", [chosen displayName], gamePath, savesPath);

        window.hidden             = YES;
        window.rootViewController = nil;
        window                    = nil;

        [UIApplication sharedApplication].idleTimerDisabled = YES;
    }

    SDL_SetHint(SDL_HINT_ORIENTATIONS, "LandscapeLeft LandscapeRight");
    SDL_SetHint(SDL_HINT_TOUCH_MOUSE_EVENTS, "0"); // the engine reads fingers directly
    SDL_SetHint(SDL_HINT_IOS_HIDE_HOME_INDICATOR, "2");
    SDL_SetHint(SDL_HINT_VIDEO_ALLOW_SCREENSAVER, "0");
    return true;
}
