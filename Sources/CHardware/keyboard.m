#import <Foundation/Foundation.h>
#import <objc/message.h>
#include <dlfcn.h>
#include "CHardware.h"

// Thin wrapper over the private KeyboardBrightnessClient (CoreBrightness) behind the keyboard
// brightness keys. Written without ARC-specific constructs so it compiles either way.

static id kbd_client(void) {
    static id client = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (!dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW)) return;
        Class cls = NSClassFromString(@"KeyboardBrightnessClient");
        if (!cls) return;
        client = [[cls alloc] init];
    });
    return client;
}

static BOOL responds(id obj, NSString *sel) {
    return obj && [obj respondsToSelector:NSSelectorFromString(sel)];
}

bool kbd_builtin_id(uint64_t *out) {
    id c = kbd_client();
    if (!responds(c, @"copyKeyboardBacklightIDs") || !responds(c, @"isKeyboardBuiltIn:")) return false;
    NSArray *ids = ((id (*)(id, SEL))objc_msgSend)(c, NSSelectorFromString(@"copyKeyboardBacklightIDs"));
    if (![ids isKindOfClass:[NSArray class]]) return false;
    for (id v in ids) {
        if (![v respondsToSelector:@selector(unsignedLongLongValue)]) continue;
        uint64_t k = [v unsignedLongLongValue];
        if (((BOOL (*)(id, SEL, uint64_t))objc_msgSend)(c, NSSelectorFromString(@"isKeyboardBuiltIn:"), k)) {
            *out = k;
            return true;
        }
    }
    return false;
}

float kbd_get_brightness(uint64_t keyboard) {
    id c = kbd_client();
    if (!responds(c, @"brightnessForKeyboard:")) return -1;
    return ((float (*)(id, SEL, uint64_t))objc_msgSend)(c, NSSelectorFromString(@"brightnessForKeyboard:"), keyboard);
}

bool kbd_set_brightness(uint64_t keyboard, float value) {
    id c = kbd_client();
    if (!responds(c, @"setBrightness:fadeSpeed:commit:forKeyboard:")) return false;
    // commit:NO leaves the user's saved level alone.
    return ((BOOL (*)(id, SEL, float, int, BOOL, uint64_t))objc_msgSend)(
        c, NSSelectorFromString(@"setBrightness:fadeSpeed:commit:forKeyboard:"), value, 300, NO, keyboard);
}

bool kbd_get_auto(uint64_t keyboard) {
    id c = kbd_client();
    if (!responds(c, @"isAutoBrightnessEnabledForKeyboard:")) return false;
    return ((BOOL (*)(id, SEL, uint64_t))objc_msgSend)(c, NSSelectorFromString(@"isAutoBrightnessEnabledForKeyboard:"), keyboard);
}

bool kbd_set_auto(uint64_t keyboard, bool enabled) {
    id c = kbd_client();
    if (!responds(c, @"enableAutoBrightness:forKeyboard:")) return false;
    return ((BOOL (*)(id, SEL, BOOL, uint64_t))objc_msgSend)(c, NSSelectorFromString(@"enableAutoBrightness:forKeyboard:"), enabled, keyboard);
}
