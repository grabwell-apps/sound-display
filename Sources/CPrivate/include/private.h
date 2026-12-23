// Adapted from Crisp (https://github.com/didriksg/crisp, MIT licence, © 2026 Didrik Galteland; portions from FreeDisplay, MIT). See ThirdPartyNotices.
//
// Declarations of macOS display functions that have no public header. Every private function is declared
// weak, so a macOS release that drops one cannot stop the app from launching; Swift calls the `gsd_*`
// wrappers in shim.c, which check the symbol is there before calling it.

#ifndef GSD_CPRIVATE_H
#define GSD_CPRIVATE_H

#include <CoreGraphics/CoreGraphics.h>
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <stdbool.h>
#include <stdint.h>

#define GSD_WEAK __attribute__((weak_import))

// MARK: - CGS display modes (CoreGraphics)

// CGDisplayCopyAllDisplayModes hides GPU-scaled HiDPI variants that collide with a real EDID timing; this
// private list still carries them. Layout as measured by Crisp. modeNumber is the same number as
// CGDisplayModeGetIODisplayModeID (what CGSConfigureDisplayMode takes).
typedef struct {
    uint32_t modeNumber;   // 0
    uint32_t flags;        // 4, bit 0x40000000 = not usable for the desktop, bit 0x4 = the default timing
    uint32_t width;        // 8   size in points
    uint32_t height;       // 12
    uint32_t depth;        // 16
    uint32_t dc2[42];      // 20
    uint16_t dc3;          // 188
    uint16_t freq;         // 190 refresh rate in Hz
    uint32_t dc4[4];       // 192
    float    density;      // 208 backing scale, 2.0 = HiDPI
} GSDModeDescription;      // 212 bytes

// arg 1 is the token from CGBeginDisplayConfiguration, NOT a connection id (passing the connection id
// crashes). Sequence: CGBeginDisplayConfiguration -> this -> CGCompleteDisplayConfiguration.
extern CGError CGSConfigureDisplayMode(CGDisplayConfigRef config, CGDirectDisplayID display, int32_t modeNumber) GSD_WEAK;
extern CGError CGSGetNumberOfDisplayModes(CGDirectDisplayID display, int *nModes) GSD_WEAK;
extern CGError CGSGetDisplayModeDescriptionOfLength(CGDirectDisplayID display, int idx,
                                                    GSDModeDescription *mode, int length) GSD_WEAK;

// MARK: - SkyLight

// Switches one display on or off inside a CGBeginDisplayConfiguration transaction. On Apple silicon,
// switching off is a real disconnect (as with a closed lid): the display leaves the online list.
extern CGError SLSConfigureDisplayEnabled(CGDisplayConfigRef config, CGDirectDisplayID display, bool enabled) GSD_WEAK;
// Every display, including the ones switched off with SLSConfigureDisplayEnabled.
extern CGError SLSGetDisplayList(uint32_t maxDisplays, CGDirectDisplayID *displays, uint32_t *displayCount) GSD_WEAK;
// WindowServer's own answer to "is this mode the variable-refresh one?" (absent on some releases).
extern bool SLSIsDisplayModeVRR(CGDirectDisplayID display, int32_t modeNumber) GSD_WEAK;

// MARK: - DisplayServices (built-in panel and Apple displays)

extern int DisplayServicesGetBrightness(CGDirectDisplayID display, float *brightness) GSD_WEAK;
extern int DisplayServicesSetBrightness(CGDirectDisplayID display, float brightness) GSD_WEAK;
extern bool DisplayServicesCanChangeBrightness(CGDirectDisplayID display) GSD_WEAK;

// MARK: - CoreDisplay

extern CFDictionaryRef CoreDisplay_DisplayCreateInfoDictionary(CGDirectDisplayID display) GSD_WEAK;

// MARK: - IOAVService (DDC/CI on Apple silicon, IOKit)

typedef CFTypeRef IOAVServiceRef;
extern IOAVServiceRef IOAVServiceCreateWithService(CFAllocatorRef allocator, io_service_t service) GSD_WEAK;
extern IOReturn IOAVServiceReadI2C(IOAVServiceRef service, uint32_t chipAddress, uint32_t offset,
                                   void *outputBuffer, uint32_t outputBufferSize) GSD_WEAK;
extern IOReturn IOAVServiceWriteI2C(IOAVServiceRef service, uint32_t chipAddress, uint32_t dataAddress,
                                    void *inputBuffer, uint32_t inputBufferSize) GSD_WEAK;

// MARK: - Safe wrappers (shim.c): each returns a failure value when the system lacks the function.

CGError gsd_configure_display_mode(CGDisplayConfigRef config, CGDirectDisplayID display, int32_t modeNumber);
/// Number of rows in the private mode list, or 0.
int gsd_mode_count(CGDirectDisplayID display);
/// Fills `out` with row `index`; false when it can't be read.
bool gsd_mode_description(CGDirectDisplayID display, int index, GSDModeDescription *out);
/// -1 = the system can't say, 0 = fixed, 1 = variable refresh.
int gsd_mode_is_vrr(CGDirectDisplayID display, int32_t modeNumber);

CGError gsd_configure_display_enabled(CGDisplayConfigRef config, CGDirectDisplayID display, bool enabled);
/// Every display id including switched-off ones; returns how many were written (at most `max`).
uint32_t gsd_all_displays(CGDirectDisplayID *out, uint32_t max);

bool gsd_native_brightness_available(void);
bool gsd_can_change_brightness(CGDirectDisplayID display);
/// Brightness 0…1, or a negative value when it can't be read.
float gsd_get_brightness(CGDirectDisplayID display);
bool gsd_set_brightness(CGDirectDisplayID display, float value);

/// CoreDisplay's information dictionary for a display (+1, the caller releases it), or NULL.
CFDictionaryRef gsd_display_info(CGDirectDisplayID display) CF_RETURNS_RETAINED;

bool gsd_ddc_available(void);
/// A DDC channel for an IORegistry entry (+1), or NULL.
IOAVServiceRef gsd_av_service_create(io_service_t service) CF_RETURNS_RETAINED;
IOReturn gsd_av_write_i2c(IOAVServiceRef service, uint32_t chip, uint32_t offset, void *buffer, uint32_t size);
IOReturn gsd_av_read_i2c(IOAVServiceRef service, uint32_t chip, uint32_t offset, void *buffer, uint32_t size);

// MARK: - CGVirtualDisplay (CoreGraphics, Objective-C; macOS 14+). Property names as in Chromium's
// virtual_display_mac_util.mm. Check NSClassFromString("CGVirtualDisplay") before use.

#ifdef __OBJC__
#import <Foundation/Foundation.h>

GSD_WEAK
@interface CGVirtualDisplayDescriptor : NSObject
@property (nonatomic) CGSize   sizeInMillimeters;
@property (nonatomic) uint32_t maxPixelsWide;
@property (nonatomic) uint32_t maxPixelsHigh;
@property (nonatomic) NSPoint  whitePoint;
@property (nonatomic) NSPoint  redPrimary;
@property (nonatomic) NSPoint  greenPrimary;
@property (nonatomic) NSPoint  bluePrimary;
@property (nonatomic) dispatch_queue_t queue;
@property (nonatomic, copy) NSString *name;
@property (nonatomic) uint32_t vendorID;
@property (nonatomic) uint32_t productID;
@property (nonatomic) uint32_t serialNum;
@end

GSD_WEAK
@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(NSUInteger)width height:(NSUInteger)height refreshRate:(double)refreshRate;
@property (nonatomic, readonly) NSUInteger width;
@property (nonatomic, readonly) NSUInteger height;
@property (nonatomic, readonly) double     refreshRate;
@end

GSD_WEAK
@interface CGVirtualDisplaySettings : NSObject
@property (nonatomic) BOOL hiDPI;
@property (nonatomic, copy) NSArray *modes;
@end

GSD_WEAK
@interface CGVirtualDisplay : NSObject
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@property (nonatomic, readonly) CGDirectDisplayID displayID;
@end
#endif

#endif /* GSD_CPRIVATE_H */
