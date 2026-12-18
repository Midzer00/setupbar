#include "CHardware.h"
#include <string.h>
#include <unistd.h>
#include <dlfcn.h>

// MARK: - SMC

#define KERNEL_INDEX_SMC      2
#define SMC_CMD_READ_BYTES    5
#define SMC_CMD_WRITE_BYTES   6
#define SMC_CMD_READ_KEYINFO  9

typedef struct {
    char major, minor, build, reserved[1];
    uint16_t release;
} SMCVers;

typedef struct {
    uint16_t version, length;
    uint32_t cpuPLimit, gpuPLimit, memPLimit;
} SMCPLimit;

typedef struct {
    uint32_t dataSize;
    uint32_t dataType;
    char dataAttributes;
} SMCKeyInfo;

typedef struct {
    uint32_t key;
    SMCVers vers;
    SMCPLimit pLimitData;
    SMCKeyInfo keyInfo;
    char result, status, data8;
    uint32_t data32;
    uint8_t bytes[32];
} SMCKeyData;

static uint32_t fourcc(const char *s) {
    return ((uint32_t)s[0] << 24) | ((uint32_t)s[1] << 16) | ((uint32_t)s[2] << 8) | (uint32_t)s[3];
}

static kern_return_t smc_call(io_connect_t conn, SMCKeyData *in, SMCKeyData *out) {
    size_t outSize = sizeof(SMCKeyData);
    return IOConnectCallStructMethod(conn, KERNEL_INDEX_SMC, in, sizeof(SMCKeyData), out, &outSize);
}

io_connect_t smc_open(void) {
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!service) return 0;
    io_connect_t conn = 0;
    kern_return_t kr = IOServiceOpen(service, mach_task_self(), 0, &conn);
    IOObjectRelease(service);
    return kr == KERN_SUCCESS ? conn : 0;
}

void smc_close(io_connect_t conn) {
    if (conn) IOServiceClose(conn);
}

static bool smc_key_info(io_connect_t conn, uint32_t key, SMCKeyInfo *info) {
    SMCKeyData in, out;
    memset(&in, 0, sizeof(in));
    memset(&out, 0, sizeof(out));
    in.key = key;
    in.data8 = SMC_CMD_READ_KEYINFO;
    if (smc_call(conn, &in, &out) != KERN_SUCCESS || out.result != 0) return false;
    *info = out.keyInfo;
    return true;
}

int smc_read(io_connect_t conn, const char *key, uint8_t *outBytes, uint32_t outCapacity) {
    SMCKeyInfo info;
    uint32_t k = fourcc(key);
    if (!smc_key_info(conn, k, &info)) return -1;
    SMCKeyData in, out;
    memset(&in, 0, sizeof(in));
    memset(&out, 0, sizeof(out));
    in.key = k;
    in.keyInfo.dataSize = info.dataSize;
    in.data8 = SMC_CMD_READ_BYTES;
    if (smc_call(conn, &in, &out) != KERN_SUCCESS || out.result != 0) return -1;
    uint32_t n = info.dataSize < outCapacity ? info.dataSize : outCapacity;
    memcpy(outBytes, out.bytes, n);
    return (int)n;
}

bool smc_write(io_connect_t conn, const char *key, const uint8_t *bytes, uint32_t size) {
    SMCKeyInfo info;
    uint32_t k = fourcc(key);
    if (!smc_key_info(conn, k, &info) || info.dataSize != size || size > 32) return false;
    SMCKeyData in, out;
    memset(&in, 0, sizeof(in));
    memset(&out, 0, sizeof(out));
    in.key = k;
    in.keyInfo.dataSize = size;
    in.data8 = SMC_CMD_WRITE_BYTES;
    memcpy(in.bytes, bytes, size);
    return smc_call(conn, &in, &out) == KERN_SUCCESS && out.result == 0;
}

// MARK: - DDC

extern IOAVServiceRef IOAVServiceCreateWithService(CFAllocatorRef allocator, io_service_t service);
extern IOReturn IOAVServiceReadI2C(IOAVServiceRef service, uint32_t chipAddress, uint32_t offset, void *outputBuffer, uint32_t outputBufferSize);
extern IOReturn IOAVServiceWriteI2C(IOAVServiceRef service, uint32_t chipAddress, uint32_t dataAddress, void *inputBuffer, uint32_t inputBufferSize);

#define DDC_CHIP 0x37
#define DDC_DATA 0x51

static bool is_external(io_service_t service) {
    CFTypeRef loc = IORegistryEntryCreateCFProperty(service, CFSTR("Location"), kCFAllocatorDefault, 0);
    bool ext = false;
    if (loc) {
        ext = CFGetTypeID(loc) == CFStringGetTypeID() && CFStringCompare(loc, CFSTR("External"), 0) == kCFCompareEqualTo;
        CFRelease(loc);
    }
    return ext;
}

static IOAVServiceRef ddc_nth(int target, int *countOut) {
    io_iterator_t iter;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iter) != KERN_SUCCESS) {
        if (countOut) *countOut = 0;
        return NULL;
    }
    int idx = 0;
    IOAVServiceRef found = NULL;
    io_service_t s;
    while ((s = IOIteratorNext(iter))) {
        if (is_external(s)) {
            if (idx == target && !found) found = IOAVServiceCreateWithService(kCFAllocatorDefault, s);
            idx++;
        }
        IOObjectRelease(s);
    }
    IOObjectRelease(iter);
    if (countOut) *countOut = idx;
    return found;
}

int ddc_service_count(void) {
    int n = 0;
    ddc_nth(-1, &n);
    return n;
}

IOAVServiceRef ddc_service_at(int index) {
    return ddc_nth(index, NULL);
}

static bool number_in(CFDictionaryRef d, CFStringRef key, int64_t *out) {
    CFTypeRef v = CFDictionaryGetValue(d, key);
    return v && CFGetTypeID(v) == CFNumberGetTypeID() && CFNumberGetValue(v, kCFNumberSInt64Type, out);
}

/// Identity of the monitor behind a DCPAVServiceProxy. The proxy hangs off the display coprocessor
/// (dcpextN); its parent is named "dispextN:dcpav-service-epic:0", and the dispextN node holds the
/// framebuffer (AppleCLCD2) whose ProductAttributes come from the monitor's EDID.
static bool proxy_identity(io_service_t proxy, int64_t *vendor, int64_t *model, int64_t *serial) {
    io_registry_entry_t parent;
    if (IORegistryEntryGetParentEntry(proxy, kIOServicePlane, &parent) != KERN_SUCCESS) return false;
    io_name_t name;
    kern_return_t kr = IORegistryEntryGetName(parent, name);
    IOObjectRelease(parent);
    if (kr != KERN_SUCCESS) return false;
    char *colon = strchr(name, ':');
    if (!colon) return false;
    *colon = 0;

    io_service_t node = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceNameMatching(name));
    if (!node) return false;
    bool found = false;
    io_iterator_t it;
    if (IORegistryEntryCreateIterator(node, kIOServicePlane, kIORegistryIterateRecursively, &it) == KERN_SUCCESS) {
        io_registry_entry_t child;
        while (!found && (child = IOIteratorNext(it))) {
            CFTypeRef attrs = IORegistryEntryCreateCFProperty(child, CFSTR("DisplayAttributes"), kCFAllocatorDefault, 0);
            if (attrs) {
                CFTypeRef pa = CFGetTypeID(attrs) == CFDictionaryGetTypeID()
                    ? CFDictionaryGetValue(attrs, CFSTR("ProductAttributes")) : NULL;
                if (pa && CFGetTypeID(pa) == CFDictionaryGetTypeID()) {
                    found = number_in(pa, CFSTR("LegacyManufacturerID"), vendor);
                    if (!number_in(pa, CFSTR("ProductID"), model)) *model = -1;
                    if (!number_in(pa, CFSTR("SerialNumber"), serial)) *serial = -1;
                }
                CFRelease(attrs);
            }
            IOObjectRelease(child);
        }
        IOObjectRelease(it);
    }
    IOObjectRelease(node);
    return found;
}

IOAVServiceRef ddc_service_for_display(uint32_t vendor, uint32_t model, uint32_t serial, int occurrence, int fallbackIndex) {
    io_iterator_t iter;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iter) != KERN_SUCCESS)
        return NULL;
    // Score every external proxy: 2 = vendor+model+serial, 1 = vendor+model.
    enum { MAX = 16 };
    io_service_t candidates[MAX];
    int scores[MAX], count = 0, top = 0;
    io_service_t s;
    while ((s = IOIteratorNext(iter))) {
        int64_t v = -1, m = -1, n = -1;
        if (count < MAX && is_external(s) && proxy_identity(s, &v, &m, &n) && v == vendor && m == model) {
            int score = (serial != 0 && n == serial) ? 2 : 1;
            candidates[count] = s;
            scores[count++] = score;
            if (score > top) top = score;
        } else {
            IOObjectRelease(s);
        }
    }
    IOObjectRelease(iter);

    // Identical monitors (same score): take the occurrence-th one, in registry order.
    io_service_t chosen = 0;
    int seen = 0;
    for (int i = 0; i < count; i++) {
        if (scores[i] == top && !chosen && (seen++ == occurrence || i == count - 1)) chosen = candidates[i];
    }
    IOAVServiceRef service = chosen ? IOAVServiceCreateWithService(kCFAllocatorDefault, chosen) : NULL;
    for (int i = 0; i < count; i++) IOObjectRelease(candidates[i]);
    if (!service && fallbackIndex >= 0) service = ddc_nth(fallbackIndex, NULL);
    return service;
}

int ddc_capabilities(IOAVServiceRef service, char *buffer, int size) {
    if (!service || size < 1) return 0;
    int len = 0;
    uint16_t offset = 0;
    // The capabilities string comes in chunks of up to 32 bytes; an empty chunk ends it.
    for (int chunk = 0; chunk < 96 && len < size - 1; chunk++) {
        uint8_t data[5] = {0x83, 0xF3, offset >> 8, offset & 0xFF, 0};
        data[4] = 0x6E ^ 0x51 ^ data[0] ^ data[1] ^ data[2] ^ data[3];
        int got = -1;
        for (int attempt = 0; attempt < 5 && got < 0; attempt++) {
            if (IOAVServiceWriteI2C(service, DDC_CHIP, DDC_DATA, data, sizeof(data)) != kIOReturnSuccess) { usleep(20000); continue; }
            usleep(50000);
            uint8_t reply[40] = {0};
            if (IOAVServiceReadI2C(service, DDC_CHIP, 0, reply, 38) != kIOReturnSuccess) { usleep(20000); continue; }
            int n = (reply[1] & 0x7F) - 3;   // payload after the E3 opcode and the 2-byte offset
            if (reply[2] != 0xE3 || n < 0 || n > 32) { usleep(20000); continue; }
            if (len + n > size - 1) n = size - 1 - len;
            memcpy(buffer + len, reply + 5, n);
            len += n;
            got = n;
        }
        if (got <= 0) break;
        offset += got;
    }
    buffer[len] = 0;
    return len;
}

bool ddc_write(IOAVServiceRef service, uint8_t vcp, uint16_t value) {
    if (!service) return false;
    uint8_t data[6] = {0x84, 0x03, vcp, (uint8_t)(value >> 8), (uint8_t)(value & 0xFF), 0};
    data[5] = 0x6E ^ DDC_DATA ^ data[0] ^ data[1] ^ data[2] ^ data[3] ^ data[4];
    IOReturn r = kIOReturnError;
    for (int i = 0; i < 2; i++) {
        usleep(10000);
        r = IOAVServiceWriteI2C(service, DDC_CHIP, DDC_DATA, data, sizeof(data));
    }
    return r == kIOReturnSuccess;
}

bool ddc_read(IOAVServiceRef service, uint8_t vcp, uint16_t *current, uint16_t *maximum) {
    if (!service) return false;
    uint8_t req[4] = {0x82, 0x01, vcp, 0};
    req[3] = 0x6E ^ DDC_DATA ^ req[0] ^ req[1] ^ req[2];
    for (int attempt = 0; attempt < 4; attempt++) {
        uint8_t reply[12] = {0};
        usleep(10000);
        if (IOAVServiceWriteI2C(service, DDC_CHIP, DDC_DATA, req, sizeof(req)) != kIOReturnSuccess) continue;
        usleep(50000);
        if (IOAVServiceReadI2C(service, DDC_CHIP, 0, reply, sizeof(reply)) != kIOReturnSuccess) continue;
        // reply: [src, len, 0x02, result, vcp, type, maxH, maxL, curH, curL, chk]
        if (reply[2] != 0x02 || reply[3] != 0x00 || reply[4] != vcp) continue;
        if (maximum) *maximum = ((uint16_t)reply[6] << 8) | reply[7];
        if (current) *current = ((uint16_t)reply[8] << 8) | reply[9];
        return true;
    }
    return false;
}

// MARK: - Built-in brightness

typedef int (*DSGetFn)(uint32_t, float *);
typedef int (*DSSetFn)(uint32_t, float);

static void *display_services(void) {
    static void *handle = NULL;
    if (!handle) handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW);
    return handle;
}

bool builtin_get_brightness(uint32_t displayID, float *out) {
    DSGetFn fn = (DSGetFn)dlsym(display_services(), "DisplayServicesGetBrightness");
    return fn && fn(displayID, out) == 0;
}

bool builtin_set_brightness(uint32_t displayID, float value) {
    DSSetFn fn = (DSSetFn)dlsym(display_services(), "DisplayServicesSetBrightness");
    return fn && fn(displayID, value) == 0;
}
