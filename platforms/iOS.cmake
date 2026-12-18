# iOS (iPhone / iPad) build of RSDKv4 with a multi-game launcher, for the Xcode generator:
#
#   cmake -B build-ios -G Xcode -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_ARCHITECTURES=arm64 \
#         -DCMAKE_OSX_DEPLOYMENT_TARGET=13.0 -DSDL2_DIR=<sdl2 install>/lib/cmake/SDL2 -DRETRO_DISABLE_PLUS=ON
#
# Expected dependencies (.github/workflows/build-ios.yml fetches them):
#   dependencies/ios/libogg      libogg source (1.3.x)
#   dependencies/ios/libvorbis   libvorbis source (1.3.x)
#   SDL2 built for iOS as a static library, installed where SDL2_DIR points
#
# No game data is bundled. The app opens a game library (dependencies/ios/iOSLauncher.mm); games live in
# Files app > On My iPhone > RSDKv4 > Games > <Game Name> > Data.rsdk.
# The library loops optional background music from Documents/Launcher/ (dependencies/ios/LauncherMusic.mm); none is bundled.

set(DEP_PATH ios)

if(NOT CMAKE_OSX_DEPLOYMENT_TARGET)
    set(CMAKE_OSX_DEPLOYMENT_TARGET 13.0) # std::filesystem (mod loader) needs iOS 13
endif()

if(NOT DEFINED RETRO_IOS_BUNDLE_ID)
    set(RETRO_IOS_BUNDLE_ID "io.github.yello4.rsdkv4")
endif()

if(NOT DEFINED RETRO_IOS_PORT_VERSION)
    set(RETRO_IOS_PORT_VERSION "dev")
endif()

set(RETRO_IOS_RESOURCES
    ${CMAKE_SOURCE_DIR}/dependencies/ios/Base.lproj/LaunchScreen.storyboard
    ${CMAKE_SOURCE_DIR}/dependencies/ios/Assets.xcassets
)

add_executable(RetroEngine MACOSX_BUNDLE
    ${RETRO_FILES}
    ${CMAKE_SOURCE_DIR}/dependencies/ios/iOSLauncher.mm
    ${CMAKE_SOURCE_DIR}/dependencies/ios/LauncherMusic.mm
    ${RETRO_IOS_RESOURCES}
)

target_compile_definitions(RetroEngine PRIVATE RSDK_IOS_PORT_VERSION="${RETRO_IOS_PORT_VERSION}" GLES_SILENCE_DEPRECATION=1)
set_source_files_properties(
    ${CMAKE_SOURCE_DIR}/dependencies/ios/iOSLauncher.mm
    ${CMAKE_SOURCE_DIR}/dependencies/ios/LauncherMusic.mm
    PROPERTIES COMPILE_FLAGS "-fobjc-arc")
target_include_directories(RetroEngine PRIVATE ${CMAKE_SOURCE_DIR}/dependencies/ios)

# libogg needs config_types.h (upstream keeps one for Android)
set(RETRO_IOS_OGG_CONFIG ${CMAKE_SOURCE_DIR}/dependencies/ios/libogg/include/ogg/config_types.h)
if(NOT EXISTS ${RETRO_IOS_OGG_CONFIG} AND EXISTS ${CMAKE_SOURCE_DIR}/dependencies/android/config_types.h)
    file(COPY ${CMAKE_SOURCE_DIR}/dependencies/android/config_types.h
         DESTINATION ${CMAKE_SOURCE_DIR}/dependencies/ios/libogg/include/ogg/)
endif()

set(COMPILE_OGG TRUE)
set(COMPILE_VORBIS TRUE)
set(OGG_FLAGS -ffast-math -fsigned-char -O2 -w)
set(VORBIS_FLAGS -ffast-math -fsigned-char -O2 -w)

find_package(SDL2 CONFIG REQUIRED)

if(TARGET SDL2::SDL2main)
    target_link_libraries(RetroEngine SDL2::SDL2main)
endif()

if(TARGET SDL2::SDL2-static)
    target_link_libraries(RetroEngine SDL2::SDL2-static)
else()
    target_link_libraries(RetroEngine SDL2::SDL2)
endif()

target_link_libraries(RetroEngine
    "-framework Foundation"
    "-framework UIKit"
    "-framework CoreGraphics"
    "-framework QuartzCore"
    "-framework OpenGLES"
    "-framework Metal"
    "-framework CoreVideo"
    "-framework CoreAudio"
    "-framework AudioToolbox"
    "-framework AVFoundation"
    "-framework CoreMotion"
    "-framework CoreHaptics"
    "-framework CoreBluetooth"
    "-framework GameController"
    "-framework MobileCoreServices"
    iconv
)

set_target_properties(RetroEngine PROPERTIES
    CXX_STANDARD 17
    CXX_STANDARD_REQUIRED ON
    MACOSX_BUNDLE TRUE
    MACOSX_BUNDLE_INFO_PLIST ${CMAKE_SOURCE_DIR}/dependencies/ios/Info.plist
    MACOSX_BUNDLE_GUI_IDENTIFIER ${RETRO_IOS_BUNDLE_ID}
    MACOSX_BUNDLE_BUNDLE_VERSION ${RETRO_IOS_PORT_VERSION}
    MACOSX_BUNDLE_SHORT_VERSION_STRING ${RETRO_IOS_PORT_VERSION}
    RESOURCE "${RETRO_IOS_RESOURCES}"
    XCODE_ATTRIBUTE_PRODUCT_BUNDLE_IDENTIFIER ${RETRO_IOS_BUNDLE_ID}
    XCODE_ATTRIBUTE_TARGETED_DEVICE_FAMILY "1,2"
    XCODE_ATTRIBUTE_IPHONEOS_DEPLOYMENT_TARGET ${CMAKE_OSX_DEPLOYMENT_TARGET}
    XCODE_ATTRIBUTE_ENABLE_BITCODE NO
    XCODE_ATTRIBUTE_ASSETCATALOG_COMPILER_APPICON_NAME AppIcon
    XCODE_ATTRIBUTE_CODE_SIGNING_ALLOWED NO
    XCODE_ATTRIBUTE_CODE_SIGNING_REQUIRED NO
    XCODE_ATTRIBUTE_CODE_SIGN_IDENTITY ""
)
