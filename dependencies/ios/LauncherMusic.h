#ifndef LAUNCHER_MUSIC_H
#define LAUNCHER_MUSIC_H

// Background music for the iOS game library (launcher). No music ships with the app: it loops whatever audio file the
// player puts in Documents/Launcher/ (Files app > On My iPhone > <app> > Launcher), or picks with "Choose Music".
//
//   Documents/Launcher/music.ogg|.mp3|.m4a|...  used first if present
//   otherwise the first audio file in the folder (alphabetically), e.g. "Main Menu.ogg"
//
// Ogg Vorbis is stream-decoded with the libvorbis the engine already builds; everything else (mp3, m4a, aac, wav,
// aiff, caf) is stream-read with AVAudioFile. Both feed an AVAudioEngine player a few small buffers at a time, so a
// 15 minute / 30 MB track never sits decoded in memory. Ogg files with LOOPSTART / LOOPLENGTH (or LOOPEND) comments
// loop between those points; everything else loops from the end back to the start.
//
// LauncherMusic_Stop() must run before the engine starts: it stops playback, frees the decoder and the audio engine
// and deactivates the audio session so SDL's audio owns the device.

#import <UIKit/UIKit.h>

// Creates Documents/Launcher on first run and starts the music if it is turned on and a file is there.
void LauncherMusic_Start(NSString *documentsDir);
// Stops the music and releases everything. Safe to call more than once.
void LauncherMusic_Stop(void);
// Settings screen (Choose Music, Music on/off, Volume, Remove Music), for pushing onto the library's navigation stack.
UIViewController *LauncherMusic_NewSettingsController(void);

#endif
