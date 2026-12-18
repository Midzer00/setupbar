#ifndef CHARDWARE_H
#define CHARDWARE_H

#include <stdint.h>
#include <stdbool.h>
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>

// MARK: - SMC (writes require root; used by the privileged helper)

/// Opens the AppleSMC user client. Returns 0 on failure.
io_connect_t smc_open(void);
void smc_close(io_connect_t conn);

/// Reads up to `outCapacity` bytes of the 4-char key. Returns the byte count, or -1.
int smc_read(io_connect_t conn, const char *key, uint8_t *out, uint32_t outCapacity);

/// Writes `size` bytes; size must match the key's size. Returns true on success.
bool smc_write(io_connect_t conn, const char *key, const uint8_t *bytes, uint32_t size);

// MARK: - DDC (Apple Silicon IOAVService)

typedef CFTypeRef IOAVServiceRef;

/// Number of external AV services found (one per external display, in registry order).
int ddc_service_count(void);

/// Returns a retained IOAVServiceRef for the nth external display, or NULL. Release with CFRelease.
IOAVServiceRef ddc_service_at(int index);
/// DDC service of the external monitor with this CGDisplay vendor/model/serial (matched through the
/// framebuffer's EDID attributes). `occurrence` picks among identical monitors; falls back to the
/// fallbackIndex-th external service when nothing matches (-1 = none).
IOAVServiceRef ddc_service_for_display(uint32_t vendor, uint32_t model, uint32_t serial, int occurrence, int fallbackIndex);

/// Reads a VCP code. Returns true on success.
bool ddc_read(IOAVServiceRef service, uint8_t vcp, uint16_t *current, uint16_t *maximum);

/// Writes a VCP code. Returns true on success.
bool ddc_write(IOAVServiceRef service, uint8_t vcp, uint16_t value);
/// Reads the monitor's MCCS capabilities string ("(prot(monitor)…vcp(… 60(0F 11 12) …)…)").
/// Slow (one I2C round trip per 32 bytes, ~1 s); returns its length, 0 on failure.
int ddc_capabilities(IOAVServiceRef service, char *buffer, int size);

// MARK: - Built-in display brightness (DisplayServices)

/// Reads the built-in panel brightness (0...1). Returns false if the display can't be controlled.
bool builtin_get_brightness(uint32_t displayID, float *out);

/// Sets the built-in panel brightness (0...1).
bool builtin_set_brightness(uint32_t displayID, float value);

// MARK: - Native charge limit (PowerUI, macOS 26+)

/// True if the system supports the built-in maximum charge limit.
bool mcl_supported(void);

/// Current limit in percent (100 = no limit), or -1 on error.
int mcl_get_limit(void);

/// Sets the limit (one of the values from mcl_available). Returns true on success.
bool mcl_set_limit(int percent);

/// Fills `out` with the allowed limits. Returns the count.
int mcl_available(int *out, int capacity);

// MARK: - Keyboard backlight (CoreBrightness)

/// Finds the built-in keyboard's backlight. Returns false if there is none.
bool kbd_builtin_id(uint64_t *out);

/// Current backlight level (0...1), or -1 on error.
float kbd_get_brightness(uint64_t keyboard);

/// Sets the level without saving it as the user's choice.
bool kbd_set_brightness(uint64_t keyboard, float value);

/// "Adjust keyboard brightness in low light".
bool kbd_get_auto(uint64_t keyboard);
bool kbd_set_auto(uint64_t keyboard, bool enabled);

#endif
