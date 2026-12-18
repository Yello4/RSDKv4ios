// Launcher background music for the iOS game library. See LauncherMusic.h.

#import <AVFoundation/AVFoundation.h>
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

#include <atomic>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

#include <vorbis/codec.h>
#include <vorbis/vorbisfile.h>

#include "LauncherMusic.h"

#pragma clang diagnostic ignored "-Wdeprecated-declarations"

static NSString *const LMFolderName     = @"Launcher";
static NSString *const LMEnabledKey     = @"LauncherMusicEnabled";
static NSString *const LMVolumeKey      = @"LauncherMusicVolume";
static const AVAudioFrameCount LMFrames = 16384; // per buffer (~0.37 s at 44.1 kHz)
static const int LMBufferCount          = 4;     // buffers kept queued (~1.5 s ahead)

static NSString *gDocs = nil;

static NSString *LMFolder(void)
{
    if (!gDocs)
        gDocs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    return [gDocs stringByAppendingPathComponent:LMFolderName];
}

static NSString *LMAppName(void)
{
    NSDictionary *info = [NSBundle mainBundle].infoDictionary;
    return info[@"CFBundleDisplayName"] ?: info[@"CFBundleName"] ?: @"this app";
}

static NSArray<NSString *> *LMExtensions(void)
{
    // order = preference for music.<ext>
    return @[ @"ogg", @"mp3", @"m4a", @"oga", @"aac", @"wav", @"aif", @"aiff", @"caf" ];
}

static BOOL LMIsAudioName(NSString *name)
{
    if (!name.length || [name hasPrefix:@"."])
        return NO;
    return [LMExtensions() containsObject:name.pathExtension.lowercaseString];
}

static BOOL LMIsOgg(NSString *path)
{
    NSString *ext = path.pathExtension.lowercaseString;
    return [ext isEqualToString:@"ogg"] || [ext isEqualToString:@"oga"];
}

static BOOL LMEnabled(void)
{
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    return [d objectForKey:LMEnabledKey] ? [d boolForKey:LMEnabledKey] : YES;
}

static float LMVolume(void)
{
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    float v           = [d objectForKey:LMVolumeKey] ? [d floatForKey:LMVolumeKey] : 0.7f;
    return v < 0 ? 0 : (v > 1 ? 1 : v);
}

static void LMEnsureFolder(void)
{
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *dir     = LMFolder();
    [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *readme = [dir stringByAppendingPathComponent:@"About this folder.txt"];
    if (![fm fileExistsAtPath:readme]) {
        NSString *text = [NSString
            stringWithFormat:@"Launcher music for %@\n\n"
                             @"Put one audio file here (.ogg, .mp3, .m4a or .wav, e.g. \"Main Menu.ogg\") and the game library loops it.\n"
                             @"A file named music.ogg / music.mp3 / music.m4a wins if there are several; otherwise the first file\n"
                             @"alphabetically plays. Or use the music button in the library: Choose Music, Music on/off, Volume, Remove Music.\n\n"
                             @"No music comes with the app; use a file you own. The music stops as soon as a game starts.\n"
                             @"Ogg files with LOOPSTART/LOOPLENGTH tags loop between those points.\n",
                             LMAppName()];
        [text writeToFile:readme atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
}

// The track the launcher plays, or nil.
static NSString *LMCurrentFile(void)
{
    NSString *dir          = LMFolder();
    NSArray<NSString *> *all = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:nil] ?: @[];
    NSMutableArray<NSString *> *audio = [NSMutableArray array];
    for (NSString *name in all) {
        BOOL isDir = NO;
        if (LMIsAudioName(name) && [[NSFileManager defaultManager] fileExistsAtPath:[dir stringByAppendingPathComponent:name] isDirectory:&isDir] && !isDir)
            [audio addObject:name];
    }
    for (NSString *ext in LMExtensions())
        for (NSString *name in audio)
            if ([name.stringByDeletingPathExtension caseInsensitiveCompare:@"music"] == NSOrderedSame && [name.pathExtension caseInsensitiveCompare:ext] == NSOrderedSame)
                return [dir stringByAppendingPathComponent:name];
    [audio sortUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
    return audio.count ? [dir stringByAppendingPathComponent:audio.firstObject] : nil;
}

// ---------------------------------------------------------------------------------------------
// decoders: fill a float32 non-interleaved buffer from the current position, a chunk at a time
// ---------------------------------------------------------------------------------------------

@protocol LMDecoder <NSObject>
@property (nonatomic, readonly) AVAudioFormat *format;
- (AVAudioFrameCount)readInto:(AVAudioPCMBuffer *)buffer; // 0 = end of the loop
- (BOOL)rewind;                                         // back to the loop start
- (void)close;
@end

@interface LMVorbisDecoder : NSObject <LMDecoder> {
    OggVorbis_File _vf;
    BOOL _open;
    int _channels;
    ogg_int64_t _loopStart, _loopEnd; // pcm frames; _loopEnd < 0 = end of file
}
- (instancetype)initWithPath:(NSString *)path;
@end

@implementation LMVorbisDecoder
@synthesize format = _format;

static ogg_int64_t LMCommentValue(vorbis_comment *vc, const char *key)
{
    if (!vc)
        return -1;
    size_t len = strlen(key);
    for (int i = 0; i < vc->comments; ++i) {
        const char *c = vc->user_comments[i];
        if (c && strncasecmp(c, key, len) == 0 && c[len] == '=')
            return strtoll(c + len + 1, NULL, 10);
    }
    return -1;
}

- (instancetype)initWithPath:(NSString *)path
{
    if (!(self = [super init]))
        return nil;
    if (ov_fopen(path.fileSystemRepresentation, &_vf) != 0)
        return nil;
    _open          = YES;
    vorbis_info *vi = ov_info(&_vf, -1);
    if (!vi || vi->channels < 1 || vi->rate <= 0) {
        [self close];
        return nil;
    }
    _channels = vi->channels > 2 ? 2 : vi->channels;
    _format   = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32 sampleRate:vi->rate channels:(AVAudioChannelCount)_channels interleaved:NO];

    ogg_int64_t total = ov_pcm_total(&_vf, -1);
    vorbis_comment *vc = ov_comment(&_vf, -1);
    ogg_int64_t start  = LMCommentValue(vc, "LOOPSTART");
    ogg_int64_t length = LMCommentValue(vc, "LOOPLENGTH");
    ogg_int64_t end    = LMCommentValue(vc, "LOOPEND");
    _loopStart         = (start > 0 && (total <= 0 || start < total)) ? start : 0;
    _loopEnd           = -1;
    if (length > 0)
        _loopEnd = _loopStart + length;
    else if (end > _loopStart)
        _loopEnd = end;
    if (_loopEnd >= 0 && total > 0 && _loopEnd > total)
        _loopEnd = -1;
    if (_loopEnd >= 0 && _loopEnd - _loopStart < 1024) // nonsense tags: loop the whole file
        _loopStart = 0, _loopEnd = -1;
    return self;
}

- (AVAudioFrameCount)readInto:(AVAudioPCMBuffer *)buffer
{
    if (!_open)
        return 0;
    AVAudioFrameCount cap = buffer.frameCapacity, filled = 0;
    float *const *out     = buffer.floatChannelData;
    int holes             = 0;
    while (filled < cap) {
        int want = (int)(cap - filled);
        if (_loopEnd >= 0) {
            ogg_int64_t left = _loopEnd - ov_pcm_tell(&_vf);
            if (left <= 0)
                break;
            if (left < want)
                want = (int)left;
        }
        float **pcm = NULL;
        int link    = 0;
        long n      = ov_read_float(&_vf, &pcm, want, &link);
        if (n == OV_HOLE && ++holes < 8)
            continue;
        if (n <= 0)
            break;
        vorbis_info *vi = ov_info(&_vf, link);
        int srcCh       = vi ? vi->channels : 1;
        for (int c = 0; c < _channels; ++c)
            memcpy(out[c] + filled, pcm[c < srcCh ? c : 0], (size_t)n * sizeof(float));
        filled += (AVAudioFrameCount)n;
    }
    buffer.frameLength = filled;
    return filled;
}

- (BOOL)rewind { return _open && ov_pcm_seek(&_vf, _loopStart) == 0; }

- (void)close
{
    if (_open)
        ov_clear(&_vf);
    _open = NO;
}

- (void)dealloc { [self close]; }
@end

@interface LMFileDecoder : NSObject <LMDecoder>
@property (nonatomic, strong) AVAudioFile *file;
- (instancetype)initWithPath:(NSString *)path;
@end

@implementation LMFileDecoder
@synthesize format = _format;

- (instancetype)initWithPath:(NSString *)path
{
    if (!(self = [super init]))
        return nil;
    NSError *err = nil;
    _file        = [[AVAudioFile alloc] initForReading:[NSURL fileURLWithPath:path] commonFormat:AVAudioPCMFormatFloat32 interleaved:NO error:&err];
    if (!_file || _file.length <= 0) {
        NSLog(@"[LauncherMusic] can't open %@: %@", path.lastPathComponent, err);
        return nil;
    }
    _format = _file.processingFormat;
    return self;
}

- (AVAudioFrameCount)readInto:(AVAudioPCMBuffer *)buffer
{
    if (!_file || _file.framePosition >= _file.length) {
        buffer.frameLength = 0;
        return 0;
    }
    if (![_file readIntoBuffer:buffer frameCount:buffer.frameCapacity error:nil])
        buffer.frameLength = 0;
    return buffer.frameLength;
}

- (BOOL)rewind
{
    if (!_file)
        return NO;
    _file.framePosition = 0;
    return YES;
}

- (void)close { _file = nil; }
@end

static id<LMDecoder> LMOpenDecoder(NSString *path)
{
    if (!path)
        return nil;
    if (LMIsOgg(path))
        return [[LMVorbisDecoder alloc] initWithPath:path];
    return [[LMFileDecoder alloc] initWithPath:path];
}

// ---------------------------------------------------------------------------------------------
// player: AVAudioEngine + AVAudioPlayerNode fed from a serial decode queue
// ---------------------------------------------------------------------------------------------

@interface LMPlayer : NSObject
@property (nonatomic, strong) AVAudioEngine *engine;
@property (nonatomic, strong) AVAudioPlayerNode *node;
@property (nonatomic, strong) id<LMDecoder> decoder; // touched on `queue` while playing
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, copy) NSString *path;
@property (nonatomic) BOOL wanted; // the launcher is up and wants music
+ (instancetype)shared;
- (void)start;
- (void)stop;
- (void)setVolume:(float)volume;
@end

@implementation LMPlayer {
    std::atomic<int> _generation;
}

+ (instancetype)shared
{
    static LMPlayer *p;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ p = [LMPlayer new]; });
    return p;
}

- (instancetype)init
{
    if ((self = [super init])) {
        _generation = 0;
        _queue      = dispatch_queue_create("launcher.music.decode", DISPATCH_QUEUE_SERIAL);
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserver:self selector:@selector(resume) name:UIApplicationDidBecomeActiveNotification object:nil];
        [nc addObserver:self selector:@selector(resume) name:AVAudioEngineConfigurationChangeNotification object:nil];
        [nc addObserver:self selector:@selector(interrupted:) name:AVAudioSessionInterruptionNotification object:nil];
    }
    return self;
}

- (void)interrupted:(NSNotification *)n
{
    if ([n.userInfo[AVAudioSessionInterruptionTypeKey] unsignedIntegerValue] == AVAudioSessionInterruptionTypeEnded)
        [self resume];
}

// After a call, Siri, a route change or coming back from the background the engine may have stopped.
- (void)resume
{
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self resume]; });
        return;
    }
    if (!self.wanted || !self.engine || self.engine.isRunning)
        return;
    [[AVAudioSession sharedInstance] setActive:YES error:nil];
    if ([self.engine startAndReturnError:nil])
        [self.node play];
    else
        [self start];
}

- (void)fill:(AVAudioPCMBuffer *)buffer generation:(int)gen
{
    if (gen != _generation.load() || !self.decoder || !self.node)
        return;
    AVAudioFrameCount n = [self.decoder readInto:buffer];
    if (n == 0) { // end of the track (or loop end): go back to the loop start, no gap
        if (![self.decoder rewind] || (n = [self.decoder readInto:buffer]) == 0) {
            NSLog(@"[LauncherMusic] decoding stopped");
            return;
        }
    }
    if (gen != _generation.load())
        return;
    __weak LMPlayer *weakSelf = self;
    [self.node scheduleBuffer:buffer
            completionHandler:^{
                LMPlayer *s = weakSelf;
                if (s)
                    dispatch_async(s.queue, ^{ [s fill:buffer generation:gen]; });
            }];
}

- (void)start
{
    [self stop];
    self.wanted = YES;
    if (!LMEnabled())
        return;
    NSString *path      = LMCurrentFile();
    id<LMDecoder> dec   = LMOpenDecoder(path);
    if (!dec) {
        if (path)
            NSLog(@"[LauncherMusic] can't play %@", path.lastPathComponent);
        return;
    }

    AVAudioSession *session = [AVAudioSession sharedInstance];
    [session setCategory:AVAudioSessionCategoryAmbient error:nil]; // mixes with other audio, follows the silent switch
    [session setActive:YES error:nil];

    AVAudioEngine *engine   = [AVAudioEngine new];
    AVAudioPlayerNode *node = [AVAudioPlayerNode new];
    [engine attachNode:node];
    [engine connect:node to:engine.mainMixerNode format:dec.format];
    engine.mainMixerNode.outputVolume = LMVolume();
    [engine prepare];
    NSError *err = nil;
    if (![engine startAndReturnError:&err]) {
        NSLog(@"[LauncherMusic] audio engine failed: %@", err);
        [dec close];
        return;
    }

    self.engine  = engine;
    self.node    = node;
    self.path    = path;
    int gen      = ++_generation;
    dispatch_sync(self.queue, ^{
        self.decoder = dec;
        for (int i = 0; i < LMBufferCount; ++i)
            [self fill:[[AVAudioPCMBuffer alloc] initWithPCMFormat:dec.format frameCapacity:LMFrames] generation:gen];
    });
    [node play];
    NSLog(@"[LauncherMusic] playing %@", path.lastPathComponent);
}

- (void)stop
{
    self.wanted = NO;
    ++_generation;                       // pending buffer callbacks become no-ops
    dispatch_sync(self.queue, ^{});      // wait for a decode in flight
    [self.node stop];
    [self.engine stop];
    if (self.engine && self.node)
        [self.engine detachNode:self.node];
    self.node   = nil;
    self.engine = nil;
    self.path   = nil;
    dispatch_sync(self.queue, ^{
        [self.decoder close];
        self.decoder = nil;
    });
}

- (void)setVolume:(float)volume { self.engine.mainMixerNode.outputVolume = volume; }
@end

void LauncherMusic_Start(NSString *documentsDir)
{
    if (documentsDir.length)
        gDocs = [documentsDir copy];
    LMEnsureFolder();
    [[LMPlayer shared] start];
}

void LauncherMusic_Stop(void)
{
    LMPlayer *p = [LMPlayer shared];
    BOOL had    = p.engine != nil;
    [p stop];
    if (had) // hand the audio session back clean for SDL
        [[AVAudioSession sharedInstance] setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
}

// ---------------------------------------------------------------------------------------------
// settings screen
// ---------------------------------------------------------------------------------------------

enum { LMSecFile, LMSecPlayback, LMSecRemove, LMSecCount };

@interface LMSettingsViewController : UITableViewController <UIDocumentPickerDelegate>
@end

@implementation LMSettingsViewController

- (instancetype)init
{
    if ((self = [super initWithStyle:UITableViewStyleGrouped]))
        self.title = @"Launcher Music";
    return self;
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    [self.tableView reloadData];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return LMSecCount; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    switch (section) {
        case LMSecFile: return 2;
        case LMSecPlayback: return 2;
        default: return LMCurrentFile() ? 1 : 0;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    if (section == LMSecFile)
        return [NSString stringWithFormat:@"Loops the audio file in Files > On My iPhone > %@ > %@ (.ogg, .mp3, .m4a or .wav). "
                                          @"No music comes with the app: choose a file you own. A file named music.ogg / .mp3 / .m4a "
                                          @"wins if there are several.",
                                          LMAppName(), LMFolderName];
    if (section == LMSecPlayback)
        return @"Plays only in the library and stops when a game starts. The silent switch mutes it.";
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip
{
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    NSString *file        = LMCurrentFile();
    if (ip.section == LMSecFile && ip.row == 0) {
        cell.textLabel.text           = file ? file.lastPathComponent : @"No music";
        cell.textLabel.numberOfLines  = 2;
        cell.imageView.image          = [UIImage systemImageNamed:file ? @"music.note" : @"speaker.slash"];
        cell.selectionStyle           = UITableViewCellSelectionStyleNone;
        if (file) {
            long long size = [[[NSFileManager defaultManager] attributesOfItemAtPath:file error:nil] fileSize];
            NSString *state = !LMEnabled() ? @"Off" : ([LMPlayer shared].engine ? @"Playing" : @"Can't play this file");
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@", [NSByteCountFormatter stringFromByteCount:size countStyle:NSByteCountFormatterCountStyleFile], state];
        } else {
            cell.detailTextLabel.text = @"Choose a file below or put one in the Launcher folder";
        }
        cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    } else if (ip.section == LMSecFile) {
        cell.textLabel.text      = @"Choose Music…";
        cell.textLabel.textColor = cell.tintColor ?: [UIColor systemBlueColor];
        cell.imageView.image     = [UIImage systemImageNamed:@"folder"];
    } else if (ip.section == LMSecPlayback && ip.row == 0) {
        cell.textLabel.text     = @"Music";
        cell.selectionStyle     = UITableViewCellSelectionStyleNone;
        UISwitch *sw            = [UISwitch new];
        sw.on                   = LMEnabled();
        [sw addTarget:self action:@selector(toggled:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = sw;
    } else if (ip.section == LMSecPlayback) {
        cell.selectionStyle  = UITableViewCellSelectionStyleNone;
        cell.imageView.image = [UIImage systemImageNamed:@"speaker.wave.2"];
        UISlider *slider     = [[UISlider alloc] initWithFrame:CGRectMake(0, 0, 260, 34)];
        slider.minimumValue  = 0;
        slider.maximumValue  = 1;
        slider.value         = LMVolume();
        [slider addTarget:self action:@selector(volumeChanged:) forControlEvents:UIControlEventValueChanged];
        cell.textLabel.text = @"Volume";
        cell.accessoryView  = slider;
    } else {
        cell.textLabel.text      = @"Remove Music";
        cell.textLabel.textColor = [UIColor systemRedColor];
        cell.imageView.image     = [UIImage systemImageNamed:@"trash"];
        cell.imageView.tintColor = [UIColor systemRedColor];
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip
{
    [tableView deselectRowAtIndexPath:ip animated:YES];
    if (ip.section == LMSecFile && ip.row == 1)
        [self chooseMusic];
    else if (ip.section == LMSecRemove)
        [self confirmRemove:[tableView cellForRowAtIndexPath:ip]];
}

- (void)toggled:(UISwitch *)sw
{
    [[NSUserDefaults standardUserDefaults] setBool:sw.on forKey:LMEnabledKey];
    if (sw.on)
        [[LMPlayer shared] start];
    else
        LauncherMusic_Stop();
    [LMPlayer shared].wanted = YES;
    [self.tableView reloadData];
}

- (void)volumeChanged:(UISlider *)slider
{
    [[NSUserDefaults standardUserDefaults] setFloat:slider.value forKey:LMVolumeKey];
    [[LMPlayer shared] setVolume:slider.value];
}

- (void)message:(NSString *)title text:(NSString *)text
{
    UIAlertController *a = [UIAlertController alertControllerWithTitle:title message:text preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}

- (void)chooseMusic
{
    NSArray *types = @[ @"public.audio", @"public.mp3", @"public.mpeg-4-audio", @"com.microsoft.waveform-audio", @"org.xiph.ogg", @"org.xiph.ogg-vorbis",
                        @"public.data" ]; // .ogg has no system type on most iOS versions; public.data lets it be picked
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initWithDocumentTypes:types inMode:UIDocumentPickerModeImport];
    picker.delegate                        = self;
    picker.allowsMultipleSelection         = NO;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)removeAudioFilesExcept:(NSString *)keep
{
    NSString *dir = LMFolder();
    for (NSString *name in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:nil])
        if (LMIsAudioName(name) && ![name isEqualToString:keep])
            [[NSFileManager defaultManager] removeItemAtPath:[dir stringByAppendingPathComponent:name] error:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls
{
    NSURL *url = urls.firstObject;
    if (!url)
        return;
    NSString *name = url.lastPathComponent;
    if (!LMIsAudioName(name)) {
        [self message:@"Not a music file" text:@"Pick an .ogg, .mp3, .m4a or .wav file."];
        return;
    }

    BOOL scoped = [url startAccessingSecurityScopedResource];
    LMEnsureFolder();
    LauncherMusic_Stop(); // never copy over a file that is being read
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *tmp     = [LMFolder() stringByAppendingPathComponent:@".incoming"];
    [fm removeItemAtPath:tmp error:nil];
    NSError *err = nil;
    BOOL ok      = [fm copyItemAtPath:url.path toPath:tmp error:&err];
    if (scoped)
        [url stopAccessingSecurityScopedResource];
    if (!ok) {
        [fm removeItemAtPath:tmp error:nil];
        [[LMPlayer shared] start];
        [self.tableView reloadData];
        [self message:@"Couldn't copy the file" text:err.localizedDescription ?: @"Try again."];
        return;
    }

    [self removeAudioFilesExcept:nil]; // the launcher plays one track: the new one replaces the old
    NSString *dest = [LMFolder() stringByAppendingPathComponent:name];
    [fm moveItemAtPath:tmp toPath:dest error:nil];

    id<LMDecoder> probe = LMOpenDecoder(dest);
    BOOL playable       = probe != nil;
    [probe close];
    if (!playable) {
        [fm removeItemAtPath:dest error:nil];
        [self.tableView reloadData];
        [self message:@"Can't play this file" text:@"It isn't a readable Ogg Vorbis, MP3, AAC/M4A or WAV file. Try another one."];
        return;
    }
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:LMEnabledKey];
    [[LMPlayer shared] start];
    [self.tableView reloadData];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentAtURL:(NSURL *)url
{
    [self documentPicker:controller didPickDocumentsAtURLs:@[ url ]];
}

- (void)confirmRemove:(UIView *)source
{
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Remove music?"
                                                               message:@"Deletes the music file from the Launcher folder. The library goes quiet until you choose another."
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    __weak LMSettingsViewController *weakSelf = self;
    [a addAction:[UIAlertAction actionWithTitle:@"Remove"
                                          style:UIAlertActionStyleDestructive
                                        handler:^(UIAlertAction *x) {
                                            LauncherMusic_Stop();
                                            [LMPlayer shared].wanted = YES;
                                            [weakSelf removeAudioFilesExcept:nil];
                                            [weakSelf.tableView reloadData];
                                        }]];
    [self presentViewController:a animated:YES completion:nil];
}

@end

UIViewController *LauncherMusic_NewSettingsController(void) { return [LMSettingsViewController new]; }
