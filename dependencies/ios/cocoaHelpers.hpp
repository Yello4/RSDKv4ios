#ifndef COCOA_HELPERS_H
#define COCOA_HELPERS_H

// iOS port helpers, implemented in dependencies/ios/iOSLauncher.mm.
//
// The app opens a game library before the engine starts. Each game lives in its own folder:
//   Documents/Games/<Game Name>/Data.rsdk   (or a Data/ folder)
//   Documents/Games/<Game Name>/saves/      save files (SData.bin / UData.bin)
//   Documents/Games/<Game Name>/mods/       mods for that game only (mods/modconfig.ini)
//   Documents/Games/<Game Name>/settings.ini, log.txt, game.json, icon.png, banner.png, logo.png
// A Data.rsdk placed straight in Documents (the old layout) still shows up as a game that uses Documents itself.

#if RETRO_USING_OPENGL
#include <OpenGLES/ES1/gl.h>
#endif

// Shows the game library and waits for the player to pick a game. Changes the working folder to that game's folder
// so every relative path the engine uses (Data.rsdk, settings.ini, log.txt, mods/) lands there.
// Returns false when the app should not start the engine.
bool iOS_PrepareLaunch(void);

// The chosen game's folder (absolute, no trailing slash).
const char *iOS_GetGamePath(void);

// Where the engine writes save files on iOS (Userdata.cpp): the chosen game's saves/ folder (absolute, no trailing slash).
const char *getDocumentsPath(void);

#if RETRO_USING_OPENGL
// SDL's UIKit GL view draws into its own framebuffer object instead of framebuffer 0.
// Called once right after the GL context is created; iOS_DefaultFramebuffer() then returns it.
void iOS_CaptureDefaultFramebuffer(void);
GLuint iOS_DefaultFramebuffer(void);
#endif

#endif
