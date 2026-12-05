#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach-o/nlist.h>
#import <objc/message.h>
#include <string.h>

#include "SkyLightBridge.h"

// macOS 27 refuses the plain SLSShowSpaces/SLSHideSpaces calls from a process
// other than the Dock: the Space changes, but the windows of both Spaces stay
// on screen. The bridged window-management operations are accepted. They are
// asynchronous objects sent to WindowServer through this static C++ function,
// which is in SkyLight's symbol table but not exported.
static const char *const kPerformName =
    "__ZL54SLSPerformAsynchronousBridgedWindowManagementOperationP47SLSAsynchronousBridgedWindowManagementOperation";
static const char *const kSkyLightPath =
    "/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight";
static const char *const kWindowManagementPath =
    "/System/Library/PrivateFrameworks/WindowManagement.framework/Versions/A/WindowManagement";

static void (*sPerform)(id);
static bool sLoaded;

static void *FindLocalSymbol(const char *imageNeedle, const char *name)
{
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const char *image = _dyld_get_image_name(i);
        if (!image || !strstr(image, imageNeedle)) continue;

        const struct mach_header_64 *header =
            (const struct mach_header_64 *)_dyld_get_image_header(i);
        intptr_t slide = _dyld_get_image_vmaddr_slide(i);
        const struct segment_command_64 *linkedit = NULL;
        const struct symtab_command *symtab = NULL;
        const uint8_t *cursor = (const uint8_t *)(header + 1);
        for (uint32_t c = 0; c < header->ncmds; c++) {
            const struct load_command *command = (const struct load_command *)cursor;
            if (command->cmd == LC_SEGMENT_64) {
                const struct segment_command_64 *segment =
                    (const struct segment_command_64 *)command;
                if (strcmp(segment->segname, SEG_LINKEDIT) == 0) linkedit = segment;
            } else if (command->cmd == LC_SYMTAB) {
                symtab = (const struct symtab_command *)command;
            }
            cursor += command->cmdsize;
        }
        if (!linkedit || !symtab) return NULL;

        uintptr_t base = linkedit->vmaddr - linkedit->fileoff + (uintptr_t)slide;
        const struct nlist_64 *symbols = (const struct nlist_64 *)(base + symtab->symoff);
        const char *strings = (const char *)(base + symtab->stroff);
        for (uint32_t s = 0; s < symtab->nsyms; s++) {
            if (strcmp(strings + symbols[s].n_un.n_strx, name) == 0) {
                return (void *)(symbols[s].n_value + (uintptr_t)slide);
            }
        }
        return NULL;
    }
    return NULL;
}

bool SkyLightBridgeLoad(void)
{
    if (sLoaded) return true;
    if (!dlopen(kSkyLightPath, RTLD_NOW)) return false;
    if (!dlopen(kWindowManagementPath, RTLD_NOW)) return false;
    if (!NSClassFromString(@"WMClientWindowManager")) return false;

    sPerform = (void (*)(id))FindLocalSymbol("SkyLight.framework", kPerformName);
    if (!sPerform) return false;
    for (NSString *name in @[@"SLSBridgedShowSpacesOperation",
                             @"SLSBridgedHideSpacesOperation",
                             @"SLSBridgedManagedDisplaySetCurrentSpaceOperation"]) {
        if (!NSClassFromString(name)) return false;
    }
    sLoaded = true;
    return true;
}

static bool PerformSpacesOperation(NSString *className, const uint64_t *spaces, size_t count)
{
    if (!SkyLightBridgeLoad()) return false;
    @autoreleasepool {
        NSMutableArray<NSNumber *> *list = [NSMutableArray arrayWithCapacity:count];
        for (size_t i = 0; i < count; i++) {
            [list addObject:[NSNumber numberWithUnsignedLongLong:spaces[i]]];
        }
        Class cls = NSClassFromString(className);
        if (!cls) return false;
        id operation = ((id (*)(id, SEL, id))objc_msgSend)(
            [cls alloc], sel_registerName("initWithSpaces:"), list);
        if (!operation) return false;
        sPerform(operation);
        return true;
    }
}

bool SkyLightBridgeShowSpaces(const uint64_t *spaces, size_t count)
{
    return PerformSpacesOperation(@"SLSBridgedShowSpacesOperation", spaces, count);
}

bool SkyLightBridgeHideSpaces(const uint64_t *spaces, size_t count)
{
    return PerformSpacesOperation(@"SLSBridgedHideSpacesOperation", spaces, count);
}

bool SkyLightBridgeMoveWindowsToSpace(const uint64_t *windows, size_t count,
                                      uint64_t space)
{
    if (!SkyLightBridgeLoad() || !windows || count == 0) return false;
    @autoreleasepool {
        Class cls = NSClassFromString(@"SLSBridgedMoveWindowsToManagedSpaceOperation");
        if (!cls) return false;
        NSMutableArray<NSNumber *> *list = [NSMutableArray arrayWithCapacity:count];
        for (size_t i = 0; i < count; i++) {
            [list addObject:[NSNumber numberWithUnsignedLongLong:windows[i]]];
        }
        id operation = ((id (*)(id, SEL, id, uint64_t))objc_msgSend)(
            [cls alloc], sel_registerName("initWithWindows:spaceID:"), list, space);
        if (!operation) return false;
        sPerform(operation);
        return true;
    }
}

bool SkyLightBridgeSetCurrentSpace(const char *displayUUID, uint64_t space)
{
    if (!SkyLightBridgeLoad() || !displayUUID) return false;
    @autoreleasepool {
        Class cls = NSClassFromString(@"SLSBridgedManagedDisplaySetCurrentSpaceOperation");
        if (!cls) return false;
        NSString *display = [NSString stringWithUTF8String:displayUUID];
        if (!display) return false;
        id operation = ((id (*)(id, SEL, id, uint64_t))objc_msgSend)(
            [cls alloc], sel_registerName("initWithDisplayIdentifier:spaceID:"),
            display, space);
        if (!operation) return false;
        sPerform(operation);
        return true;
    }
}
