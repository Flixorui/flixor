//
//  StageAudioLayoutFallback.c
//  FlixorTV
//
//  mpv's audio output (ao_audiounit, built into this app) asks the output
//  unit for its speaker layout before anything else, and gives up on audio
//  when the request fails. On some routes it does fail: an Apple TV whose HDMI
//  output reports 32 channels answers kAudioUnitErr_InvalidProperty (-10879),
//  and every film then plays silent while trailers (AVPlayer) are fine.
//
//  The library is prebuilt, so the two calls are replaced in this app's own
//  binary instead: when the system refuses the layout request, the replacement
//  answers "stereo", and mpv opens a plain two-channel stream, which every
//  route accepts. Any other property, and any request the system answers
//  itself, goes through untouched. Calls made by system frameworks are not
//  affected: only this binary's own symbol pointers are changed.
//
//  The proper fix is in mpv's ao_audiounit (do not treat a missing layout as
//  fatal); this file can go when the library is rebuilt with that.
//

#include "StageAudioLayoutFallback.h"

#include <AudioToolbox/AudioToolbox.h>
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <mach/mach.h>
#include <stdatomic.h>
#include <string.h>
#include <unistd.h>

typedef OSStatus (*InfoFunction)(AudioUnit, AudioUnitPropertyID, AudioUnitScope, AudioUnitElement, UInt32 *, Boolean *);
typedef OSStatus (*GetFunction)(AudioUnit, AudioUnitPropertyID, AudioUnitScope, AudioUnitElement, void *, UInt32 *);

static InfoFunction original_info;
static GetFunction original_get;
static atomic_int fallback_count;
static atomic_int installed_count;

static OSStatus fallback_info(AudioUnit unit, AudioUnitPropertyID property, AudioUnitScope scope, AudioUnitElement element,
                              UInt32 *size, Boolean *writable) {
    OSStatus status = original_info(unit, property, scope, element, size, writable);
    if (status != noErr && property == kAudioUnitProperty_AudioChannelLayout) {
        if (size) *size = (UInt32)sizeof(AudioChannelLayout);
        if (writable) *writable = false;
        return noErr;
    }
    return status;
}

static OSStatus fallback_get(AudioUnit unit, AudioUnitPropertyID property, AudioUnitScope scope, AudioUnitElement element,
                             void *data, UInt32 *size) {
    OSStatus status = original_get(unit, property, scope, element, data, size);
    if (status != noErr && property == kAudioUnitProperty_AudioChannelLayout && data && size
        && *size >= (UInt32)offsetof(AudioChannelLayout, mChannelDescriptions)) {
        AudioChannelLayout *layout = data;
        memset(layout, 0, *size);
        layout->mChannelLayoutTag = kAudioChannelLayoutTag_Stereo;
        atomic_fetch_add(&fallback_count, 1);
        return noErr;
    }
    return status;
}

/// Points one imported symbol of an image at a replacement (the fishhook method:
/// the image's symbol-pointer sections are matched to names through its
/// indirect symbol table).
static void rebind(const struct mach_header_64 *header, intptr_t slide, const char *name, void *replacement) {
    const struct segment_command_64 *linkedit = NULL;
    const struct symtab_command *symtab = NULL;
    const struct dysymtab_command *dysymtab = NULL;

    const struct load_command *command = (const struct load_command *)(header + 1);
    for (uint32_t i = 0; i < header->ncmds; i++, command = (const struct load_command *)((const char *)command + command->cmdsize)) {
        if (command->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *segment = (const struct segment_command_64 *)command;
            if (strcmp(segment->segname, SEG_LINKEDIT) == 0) linkedit = segment;
        } else if (command->cmd == LC_SYMTAB) {
            symtab = (const struct symtab_command *)command;
        } else if (command->cmd == LC_DYSYMTAB) {
            dysymtab = (const struct dysymtab_command *)command;
        }
    }
    if (!linkedit || !symtab || !dysymtab || dysymtab->nindirectsyms == 0) return;

    uintptr_t base = (uintptr_t)slide + linkedit->vmaddr - linkedit->fileoff;
    const struct nlist_64 *symbols = (const struct nlist_64 *)(base + symtab->symoff);
    const char *strings = (const char *)(base + symtab->stroff);
    const uint32_t *indirect = (const uint32_t *)(base + dysymtab->indirectsymoff);

    command = (const struct load_command *)(header + 1);
    for (uint32_t i = 0; i < header->ncmds; i++, command = (const struct load_command *)((const char *)command + command->cmdsize)) {
        if (command->cmd != LC_SEGMENT_64) continue;
        const struct segment_command_64 *segment = (const struct segment_command_64 *)command;
        if (strcmp(segment->segname, "__DATA") != 0 && strcmp(segment->segname, "__DATA_CONST") != 0) continue;
        const struct section_64 *section = (const struct section_64 *)(segment + 1);
        for (uint32_t j = 0; j < segment->nsects; j++, section++) {
            uint32_t type = section->flags & SECTION_TYPE;
            if (type != S_LAZY_SYMBOL_POINTERS && type != S_NON_LAZY_SYMBOL_POINTERS) continue;
            const uint32_t *indices = indirect + section->reserved1;
            void **pointers = (void **)((uintptr_t)slide + section->addr);
            for (uint64_t k = 0; k < section->size / sizeof(void *); k++) {
                uint32_t index = indices[k];
                if (index == INDIRECT_SYMBOL_ABS || index == INDIRECT_SYMBOL_LOCAL
                    || index == (INDIRECT_SYMBOL_LOCAL | INDIRECT_SYMBOL_ABS) || index >= symtab->nsyms) continue;
                const char *symbol = strings + symbols[index].n_un.n_strx;
                if (symbol[0] != '_' || strcmp(symbol + 1, name) != 0) continue;
                // __DATA_CONST is read-only after launch.
                vm_address_t page = (vm_address_t)&pointers[k] & ~((vm_address_t)getpagesize() - 1);
                if (vm_protect(mach_task_self(), page, (vm_size_t)getpagesize(), false, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY) != KERN_SUCCESS) continue;
                pointers[k] = replacement;
                atomic_fetch_add(&installed_count, 1);
            }
        }
    }
}

void flixor_install_audio_layout_fallback(void) {
    static atomic_flag done = ATOMIC_FLAG_INIT;
    if (atomic_flag_test_and_set(&done)) return;
    original_info = (InfoFunction)dlsym(RTLD_DEFAULT, "AudioUnitGetPropertyInfo");
    original_get = (GetFunction)dlsym(RTLD_DEFAULT, "AudioUnitGetProperty");
    if (!original_info || !original_get) return;
    // Image 0 is this app's executable, where the mpv library is linked in.
    const struct mach_header_64 *header = (const struct mach_header_64 *)_dyld_get_image_header(0);
    if (!header || header->magic != MH_MAGIC_64) return;
    intptr_t slide = _dyld_get_image_vmaddr_slide(0);
    rebind(header, slide, "AudioUnitGetPropertyInfo", (void *)fallback_info);
    rebind(header, slide, "AudioUnitGetProperty", (void *)fallback_get);
}

int flixor_audio_layout_fallback_count(void) { return atomic_load(&fallback_count); }
int flixor_audio_layout_fallback_installed(void) { return atomic_load(&installed_count) >= 2; }
