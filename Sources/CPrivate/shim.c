// Adapted from Crisp (https://github.com/didriksg/crisp, MIT licence, © 2026 Didrik Galteland; portions from FreeDisplay, MIT). See ThirdPartyNotices.
//
// Thin wrappers around the private functions in private.h. Each one checks that the (weakly linked)
// function exists on this macOS before calling it, and returns a failure value otherwise.

#include "private.h"

CGError gsd_configure_display_mode(CGDisplayConfigRef config, CGDirectDisplayID display, int32_t modeNumber) {
    if (CGSConfigureDisplayMode == NULL) return kCGErrorFailure;
    return CGSConfigureDisplayMode(config, display, modeNumber);
}

int gsd_mode_count(CGDirectDisplayID display) {
    if (CGSGetNumberOfDisplayModes == NULL) return 0;
    int count = 0;
    if (CGSGetNumberOfDisplayModes(display, &count) != kCGErrorSuccess || count < 0) return 0;
    return count;
}

bool gsd_mode_description(CGDirectDisplayID display, int index, GSDModeDescription *out) {
    if (CGSGetDisplayModeDescriptionOfLength == NULL || out == NULL) return false;
    return CGSGetDisplayModeDescriptionOfLength(display, index, out, (int)sizeof(GSDModeDescription)) == kCGErrorSuccess;
}

int gsd_mode_is_vrr(CGDirectDisplayID display, int32_t modeNumber) {
    if (SLSIsDisplayModeVRR == NULL) return -1;
    return SLSIsDisplayModeVRR(display, modeNumber) ? 1 : 0;
}

CGError gsd_configure_display_enabled(CGDisplayConfigRef config, CGDirectDisplayID display, bool enabled) {
    if (SLSConfigureDisplayEnabled == NULL) return kCGErrorFailure;
    return SLSConfigureDisplayEnabled(config, display, enabled);
}

uint32_t gsd_all_displays(CGDirectDisplayID *out, uint32_t max) {
    if (SLSGetDisplayList == NULL || out == NULL || max == 0) return 0;
    uint32_t count = 0;
    if (SLSGetDisplayList(max, out, &count) != kCGErrorSuccess) return 0;
    return count < max ? count : max;
}

bool gsd_native_brightness_available(void) {
    return DisplayServicesGetBrightness != NULL && DisplayServicesSetBrightness != NULL;
}

bool gsd_can_change_brightness(CGDirectDisplayID display) {
    if (DisplayServicesCanChangeBrightness == NULL) return false;
    return DisplayServicesCanChangeBrightness(display);
}

float gsd_get_brightness(CGDirectDisplayID display) {
    if (DisplayServicesGetBrightness == NULL) return -1;
    float value = 0;
    if (DisplayServicesGetBrightness(display, &value) != 0) return -1;
    return value;
}

bool gsd_set_brightness(CGDirectDisplayID display, float value) {
    if (DisplayServicesSetBrightness == NULL) return false;
    return DisplayServicesSetBrightness(display, value) == 0;
}

CFDictionaryRef gsd_display_info(CGDirectDisplayID display) {
    if (CoreDisplay_DisplayCreateInfoDictionary == NULL) return NULL;
    return CoreDisplay_DisplayCreateInfoDictionary(display);
}

bool gsd_ddc_available(void) {
    return IOAVServiceCreateWithService != NULL && IOAVServiceReadI2C != NULL && IOAVServiceWriteI2C != NULL;
}

IOAVServiceRef gsd_av_service_create(io_service_t service) {
    if (IOAVServiceCreateWithService == NULL) return NULL;
    return IOAVServiceCreateWithService(kCFAllocatorDefault, service);
}

IOReturn gsd_av_write_i2c(IOAVServiceRef service, uint32_t chip, uint32_t offset, void *buffer, uint32_t size) {
    if (IOAVServiceWriteI2C == NULL || service == NULL) return kIOReturnUnsupported;
    return IOAVServiceWriteI2C(service, chip, offset, buffer, size);
}

IOReturn gsd_av_read_i2c(IOAVServiceRef service, uint32_t chip, uint32_t offset, void *buffer, uint32_t size) {
    if (IOAVServiceReadI2C == NULL || service == NULL) return kIOReturnUnsupported;
    return IOAVServiceReadI2C(service, chip, offset, buffer, size);
}
