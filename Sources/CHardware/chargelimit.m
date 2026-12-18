#import <Foundation/Foundation.h>
#import <objc/message.h>
#include <dlfcn.h>
#include "CHardware.h"

// Thin wrapper over the private PowerUISmartChargeClient used by System Settings > Battery > Charge Limit.
// Written without ARC-specific constructs so it compiles either way.

static id mcl_client(void) {
    static id client = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (!dlopen("/System/Library/PrivateFrameworks/PowerUI.framework/PowerUI", RTLD_NOW)) return;
        Class cls = NSClassFromString(@"PowerUISmartChargeClient");
        SEL init = NSSelectorFromString(@"initWithClientName:");
        if (!cls || ![cls instancesRespondToSelector:init]) return;
        client = ((id (*)(id, SEL, id))objc_msgSend)([cls alloc], init, @"KVMHub");
    });
    return client;
}

static BOOL responds(id obj, NSString *sel) {
    return obj && [obj respondsToSelector:NSSelectorFromString(sel)];
}

bool mcl_supported(void) {
    id c = mcl_client();
    if (!responds(c, @"isMCLSupported")) return false;
    return ((BOOL (*)(id, SEL))objc_msgSend)(c, NSSelectorFromString(@"isMCLSupported"));
}

int mcl_get_limit(void) {
    id c = mcl_client();
    if (!responds(c, @"getMCLLimitWithError:")) return -1;
    NSError *err = nil;
    unsigned char v = ((unsigned char (*)(id, SEL, NSError **))objc_msgSend)(c, NSSelectorFromString(@"getMCLLimitWithError:"), &err);
    return err ? -1 : (int)v;
}

bool mcl_set_limit(int percent) {
    id c = mcl_client();
    if (!responds(c, @"setMCLLimit:error:") || percent < 0 || percent > 100) return false;
    NSError *err = nil;
    BOOL ok = ((BOOL (*)(id, SEL, unsigned char, NSError **))objc_msgSend)(c, NSSelectorFromString(@"setMCLLimit:error:"), (unsigned char)percent, &err);
    return ok && !err;
}

int mcl_available(int *out, int capacity) {
    id c = mcl_client();
    if (!responds(c, @"availableChargeLimitsWithError:")) return 0;
    NSError *err = nil;
    NSArray *arr = ((id (*)(id, SEL, NSError **))objc_msgSend)(c, NSSelectorFromString(@"availableChargeLimitsWithError:"), &err);
    if (err || ![arr isKindOfClass:[NSArray class]]) return 0;
    int n = 0;
    for (id v in arr) {
        if (n >= capacity) break;
        if ([v respondsToSelector:@selector(intValue)]) out[n++] = [v intValue];
    }
    return n;
}
