TARGET = tc-slate-screensaver
include(common.pri)
win32 {
    TARGET_EXT = .scr
    QMAKE_TARGET_PRODUCT = TC SLATE Screensaver
    QMAKE_TARGET_DESCRIPTION = TC SLATE Screensaver
    SOURCES += src/main_windows.cpp
    RESOURCES += clap.wav
    LIBS += -lwinmm
} else:macx {
    QMAKE_MACOSX_DEPLOYMENT_TARGET = 14.4
    QMAKE_APPLE_DEVICE_ARCHS = arm64
    QMAKE_INFO_PLIST = macos/Info.plist
    QMAKE_CXXFLAGS += -fobjc-arc
    SOURCES += src/main_macos.mm
    RESOURCES += clap.wav assets/macos/menubar-icon.svg
    LIBS += -framework AppKit -framework AVFoundation -framework IOKit -framework ServiceManagement
} else {
    SOURCES += src/main_linux.cpp
    LIBS += -lX11
}
