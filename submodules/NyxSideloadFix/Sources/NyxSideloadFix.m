// NyxSideloadFix: lets NyxGram run when re-signed with any certificate and any bundle id
// (Scarlet, ESign, AltStore, free developer accounts).
//
// A sideload certificate usually has no App Group and no shared keychain group, and the
// bundle id differs from the one the app was built for. Without a fix the app gets nil from
// containerURLForSecurityApplicationGroupIdentifier:, errSecMissingEntitlement from the
// keychain and empty group defaults, and stops on a black screen. At load time this
// installs three redirections:
//
//   1. -[NSFileManager containerURLForSecurityApplicationGroupIdentifier:] returns a folder
//      inside the app's own sandbox: Library/NyxAppGroups/<group id>.
//   2. SecItemAdd / SecItemCopyMatching / SecItemUpdate / SecItemDelete / SecKeyCreateRandomKey
//      drop kSecAttrAccessGroup, so items go to the app's default keychain group.
//   3. -[NSUserDefaults initWithSuiteName:] for "group.*" suites gives the app's standard
//      defaults.
//   4. CloudKit: +[CKContainer defaultContainer], +containerWithIdentifier: and every -init…
//      return a do-nothing stub. Without the iCloud entitlement CloudKit traps (SIGTRAP) the
//      moment a container is created; NyxGram needs no CloudKit (TelegramCore only used it for
//      Telegram's emergency datacenter list).
//
// The same source is built two ways: as NyxSideloadFix.dylib, injected into an already built
// IPA (build.sh, .github/workflows/sideloadfix.yml), and linked into the app itself
// (BUILD, a dependency of TelegramUI). If both are present, only the first copy installs.
//
// Compiled without ARC (BUILD: non_arc_srcs; build.sh: -fno-objc-arc).

#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <stdlib.h>
#include <string.h>
#include "fishhook.h"

#if __has_feature(objc_arc)
#error "NyxSideloadFix.m must be compiled without ARC"
#endif

#pragma mark - App group container

static IMP nyx_orig_containerURL = NULL;

static NSURL *nyx_containerURL(id self, SEL _cmd, NSString *groupIdentifier) {
    if ([groupIdentifier isKindOfClass:[NSString class]] && groupIdentifier.length != 0) {
        NSString *library = [NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES) firstObject];
        if (library.length != 0) {
            NSString *name = [groupIdentifier stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
            NSString *path = [[library stringByAppendingPathComponent:@"NyxAppGroups"] stringByAppendingPathComponent:name];
            [[NSFileManager defaultManager] createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:NULL];
            return [NSURL fileURLWithPath:path isDirectory:YES];
        }
    }
    return ((NSURL *(*)(id, SEL, NSString *))nyx_orig_containerURL)(self, _cmd, groupIdentifier);
}

#pragma mark - Group user defaults

static IMP nyx_orig_initWithSuiteName = NULL;

static id nyx_initWithSuiteName(id self, SEL _cmd, NSString *suiteName) {
    if ([suiteName isKindOfClass:[NSString class]] && [suiteName hasPrefix:@"group."]) {
        // A nil suite is the app's own search list, the same domains as standardUserDefaults.
        suiteName = nil;
    }
    return ((id (*)(id, SEL, NSString *))nyx_orig_initWithSuiteName)(self, _cmd, suiteName);
}

#pragma mark - Keychain access group

// Returns an autoreleased copy without access groups, or nil if the dictionary has none.
static NSDictionary *nyx_dictionaryWithoutAccessGroup(NSDictionary *dict) {
    if (![dict isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    NSMutableDictionary *result = nil;
    id group = dict[(id)kSecAttrAccessGroup];
    if (group != nil && ![group isEqual:(id)kSecAttrAccessGroupToken]) {
        result = [[dict mutableCopy] autorelease];
        [result removeObjectForKey:(id)kSecAttrAccessGroup];
    }
    id nestedKeys[2] = { (id)kSecPrivateKeyAttrs, (id)kSecPublicKeyAttrs };
    for (int i = 0; i < 2; i++) {
        NSDictionary *nested = nyx_dictionaryWithoutAccessGroup(dict[nestedKeys[i]]);
        if (nested != nil) {
            if (result == nil) {
                result = [[dict mutableCopy] autorelease];
            }
            result[nestedKeys[i]] = nested;
        }
    }
    return result;
}

static OSStatus (*nyx_orig_SecItemAdd)(CFDictionaryRef, CFTypeRef *) = NULL;
static OSStatus (*nyx_orig_SecItemCopyMatching)(CFDictionaryRef, CFTypeRef *) = NULL;
static OSStatus (*nyx_orig_SecItemUpdate)(CFDictionaryRef, CFDictionaryRef) = NULL;
static OSStatus (*nyx_orig_SecItemDelete)(CFDictionaryRef) = NULL;
static SecKeyRef (*nyx_orig_SecKeyCreateRandomKey)(CFDictionaryRef, CFErrorRef *) = NULL;

static OSStatus nyx_SecItemAdd(CFDictionaryRef attributes, CFTypeRef *result) {
    @autoreleasepool {
        NSDictionary *fixed = nyx_dictionaryWithoutAccessGroup((NSDictionary *)attributes);
        return nyx_orig_SecItemAdd(fixed != nil ? (CFDictionaryRef)fixed : attributes, result);
    }
}

static OSStatus nyx_SecItemCopyMatching(CFDictionaryRef query, CFTypeRef *result) {
    @autoreleasepool {
        NSDictionary *fixed = nyx_dictionaryWithoutAccessGroup((NSDictionary *)query);
        return nyx_orig_SecItemCopyMatching(fixed != nil ? (CFDictionaryRef)fixed : query, result);
    }
}

static OSStatus nyx_SecItemUpdate(CFDictionaryRef query, CFDictionaryRef attributesToUpdate) {
    @autoreleasepool {
        NSDictionary *fixedQuery = nyx_dictionaryWithoutAccessGroup((NSDictionary *)query);
        NSDictionary *fixedAttributes = nyx_dictionaryWithoutAccessGroup((NSDictionary *)attributesToUpdate);
        return nyx_orig_SecItemUpdate(fixedQuery != nil ? (CFDictionaryRef)fixedQuery : query, fixedAttributes != nil ? (CFDictionaryRef)fixedAttributes : attributesToUpdate);
    }
}

static OSStatus nyx_SecItemDelete(CFDictionaryRef query) {
    @autoreleasepool {
        NSDictionary *fixed = nyx_dictionaryWithoutAccessGroup((NSDictionary *)query);
        return nyx_orig_SecItemDelete(fixed != nil ? (CFDictionaryRef)fixed : query);
    }
}

static SecKeyRef nyx_SecKeyCreateRandomKey(CFDictionaryRef parameters, CFErrorRef *error) {
    @autoreleasepool {
        NSDictionary *fixed = nyx_dictionaryWithoutAccessGroup((NSDictionary *)parameters);
        return nyx_orig_SecKeyCreateRandomKey(fixed != nil ? (CFDictionaryRef)fixed : parameters, error);
    }
}

#pragma mark - CloudKit stub

// Answers every message without doing anything: void methods return, scalars return zero,
// objects return nil, except the database getters, which return the stub again so that
// container.database(with:).fetch(...) is a no-op too. Completion handlers are never called.
@interface NyxCloudKitStub : NSProxy
@end

@implementation NyxCloudKitStub

- (NSMethodSignature *)methodSignatureForSelector:(SEL)selector {
    Class classes[3] = { objc_getClass("CKContainer"), objc_getClass("CKDatabase"), [NSObject class] };
    for (int i = 0; i < 3; i++) {
        if (classes[i] != Nil && [classes[i] instancesRespondToSelector:selector]) {
            NSMethodSignature *signature = [classes[i] instanceMethodSignatureForSelector:selector];
            if (signature != nil) {
                return signature;
            }
        }
    }
    return [NSMethodSignature signatureWithObjCTypes:"v@:"];
}

- (void)forwardInvocation:(NSInvocation *)invocation {
    NSMethodSignature *signature = invocation.methodSignature;
    NSUInteger length = signature.methodReturnLength;
    if (length == 0) {
        return;
    }
    const char *type = signature.methodReturnType;
    while (*type != '\0' && strchr("rnNoORV", *type) != NULL) {
        type++;
    }
    if (*type == '@') {
        const char *name = sel_getName(invocation.selector);
        id value = nil;
        if (strncmp(name, "database", 8) == 0 || strstr(name, "CloudDatabase") != NULL) {
            value = self;
        }
        [invocation setReturnValue:&value];
        return;
    }
    void *zero = calloc(1, length);
    if (zero != NULL) {
        [invocation setReturnValue:zero];
        free(zero);
    }
}

- (BOOL)respondsToSelector:(SEL)selector {
    Class container = objc_getClass("CKContainer");
    Class database = objc_getClass("CKDatabase");
    return (container != Nil && [container instancesRespondToSelector:selector]) || (database != Nil && [database instancesRespondToSelector:selector]);
}

- (NSString *)description {
    return @"<NyxCloudKitStub>";
}

- (NSString *)debugDescription {
    return @"<NyxCloudKitStub>";
}

@end

static NyxCloudKitStub *nyx_cloudKitStub(void) {
    static NyxCloudKitStub *stub = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        stub = [NyxCloudKitStub alloc]; // NSProxy has no -init; kept for the whole process
    });
    return stub;
}

// +defaultContainer, +containerWithIdentifier: (not an init family method: returns +0).
static id nyx_ckContainerFactory(id self, SEL _cmd) {
    return nyx_cloudKitStub();
}

// -init… (init family: returns +1). The receiver, an uninitialised CKContainer from +alloc,
// is deliberately leaked: its -dealloc is not meant to run on an object that never inited.
static id nyx_ckContainerInit(id self, SEL _cmd) {
    return [nyx_cloudKitStub() retain];
}

static BOOL nyx_cloudKitStubInstalled = NO;

// Main thread at launch (constructor) or dyld's image callback; CloudKit is normally loaded
// already, as TelegramCore links it.
static void nyx_installCloudKitStub(void) {
    if (nyx_cloudKitStubInstalled) {
        return;
    }
    Class container = objc_getClass("CKContainer");
    if (container == Nil) {
        return;
    }
    nyx_cloudKitStubInstalled = YES;

    Class meta = object_getClass(container);
    const char *factories[2] = { "defaultContainer", "containerWithIdentifier:" };
    for (int i = 0; i < 2; i++) {
        Method method = class_getInstanceMethod(meta, sel_registerName(factories[i]));
        if (method != NULL) {
            method_setImplementation(method, (IMP)nyx_ckContainerFactory);
        }
    }
    unsigned int count = 0;
    Method *methods = class_copyMethodList(container, &count);
    for (unsigned int i = 0; i < count; i++) {
        if (strncmp(sel_getName(method_getName(methods[i])), "init", 4) == 0) {
            method_setImplementation(methods[i], (IMP)nyx_ckContainerInit);
        }
    }
    free(methods);
    NSLog(@"NyxSideloadFix: CloudKit disabled");
}

static void nyx_cloudKitImageAdded(const struct mach_header *header, intptr_t slide) {
    nyx_installCloudKitStub();
}

#pragma mark - Installation

// Only the app's own images (main executable, Frameworks/*) are rebound; system libraries
// keep their imports untouched.
static char nyx_appDirectory[1024];

static void nyx_rebindImage(const struct mach_header *header, intptr_t slide) {
    Dl_info info;
    if (dladdr(header, &info) == 0 || info.dli_fname == NULL) {
        return;
    }
    if (strncmp(info.dli_fname, nyx_appDirectory, strlen(nyx_appDirectory)) != 0) {
        return;
    }
    void *unused[5];
    struct rebinding rebindings[5] = {
        { "SecItemAdd", (void *)nyx_SecItemAdd, &unused[0] },
        { "SecItemCopyMatching", (void *)nyx_SecItemCopyMatching, &unused[1] },
        { "SecItemUpdate", (void *)nyx_SecItemUpdate, &unused[2] },
        { "SecItemDelete", (void *)nyx_SecItemDelete, &unused[3] },
        { "SecKeyCreateRandomKey", (void *)nyx_SecKeyCreateRandomKey, &unused[4] },
    };
    rebind_symbols_image((void *)header, slide, rebindings, 5);
}

static void nyx_swizzle(Class cls, SEL selector, IMP replacement, IMP *original) {
    Method method = class_getInstanceMethod(cls, selector);
    if (method == NULL) {
        return;
    }
    *original = method_getImplementation(method);
    method_setImplementation(method, replacement);
}

__attribute__((constructor)) static void nyx_sideloadFixInstall(void) {
    // A build that links the fix and also has the dylib injected installs it once.
    if (getenv("NYX_SIDELOADFIX_INSTALLED") != NULL) {
        return;
    }
    setenv("NYX_SIDELOADFIX_INSTALLED", "1", 1);

    @autoreleasepool {
        nyx_swizzle([NSFileManager class], @selector(containerURLForSecurityApplicationGroupIdentifier:), (IMP)nyx_containerURL, &nyx_orig_containerURL);
        nyx_swizzle([NSUserDefaults class], @selector(initWithSuiteName:), (IMP)nyx_initWithSuiteName, &nyx_orig_initWithSuiteName);

        // Now if CloudKit is loaded, otherwise when it is.
        nyx_installCloudKitStub();
        if (!nyx_cloudKitStubInstalled) {
            _dyld_register_func_for_add_image(nyx_cloudKitImageAdded);
        }

        // The originals come straight from Security, never from a GOT slot (which may still be
        // a lazy stub or already rebound).
        nyx_orig_SecItemAdd = (OSStatus (*)(CFDictionaryRef, CFTypeRef *))dlsym(RTLD_DEFAULT, "SecItemAdd");
        nyx_orig_SecItemCopyMatching = (OSStatus (*)(CFDictionaryRef, CFTypeRef *))dlsym(RTLD_DEFAULT, "SecItemCopyMatching");
        nyx_orig_SecItemUpdate = (OSStatus (*)(CFDictionaryRef, CFDictionaryRef))dlsym(RTLD_DEFAULT, "SecItemUpdate");
        nyx_orig_SecItemDelete = (OSStatus (*)(CFDictionaryRef))dlsym(RTLD_DEFAULT, "SecItemDelete");
        nyx_orig_SecKeyCreateRandomKey = (SecKeyRef (*)(CFDictionaryRef, CFErrorRef *))dlsym(RTLD_DEFAULT, "SecKeyCreateRandomKey");
        if (nyx_orig_SecItemAdd == NULL || nyx_orig_SecItemCopyMatching == NULL || nyx_orig_SecItemUpdate == NULL || nyx_orig_SecItemDelete == NULL || nyx_orig_SecKeyCreateRandomKey == NULL) {
            NSLog(@"NyxSideloadFix: Security symbols not found, keychain left as is");
            return;
        }

        // Image 0 is the main executable: <...>/NyxGram.app/<executable>.
        const char *mainPath = _dyld_get_image_name(0);
        const char *slash = mainPath != NULL ? strrchr(mainPath, '/') : NULL;
        if (slash == NULL || (size_t)(slash - mainPath) + 2 > sizeof(nyx_appDirectory)) {
            NSLog(@"NyxSideloadFix: app path unknown, keychain left as is");
            return;
        }
        memcpy(nyx_appDirectory, mainPath, (size_t)(slash - mainPath) + 1);
        nyx_appDirectory[(slash - mainPath) + 1] = '\0';

        // Called at once for every loaded image, then for each image loaded later.
        _dyld_register_func_for_add_image(nyx_rebindImage);
        NSLog(@"NyxSideloadFix: active");
    }
}
