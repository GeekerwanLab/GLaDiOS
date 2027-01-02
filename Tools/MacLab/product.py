"""Build the signed-in-package Mac runtime. No installed games or lab products."""
from __future__ import annotations

import argparse
import concurrent.futures
import os
from pathlib import Path
import shutil
import subprocess

from game import ROOT, sha256
from package_files import ADAPTERS, ENGINE, RESOURCES, validate, CLR_PACKAGE, unpack_clr
import prepare
import mono_build
import godot_mono

prepare.SOURCES.update(mono_build.SOURCES)
prepare.SOURCES.update(godot_mono.SOURCES)

LAB = ROOT / "Runtime/MacLab"


def resolve(cache: Path, offline: bool) -> None:
    for name, (_, digest) in prepare.SOURCES.items():
        path = cache / name
        if path.is_symlink() or offline and (not path.is_file() or sha256(path) != digest):
            raise ValueError(f"缺少可信的 Mac 运行环境构建依赖 {name}")
        prepare.fetch(cache, name)


def configure(source: Path) -> None:
    """Only the host's existing JIT session may supply execution memory."""
    prepare.configure_bg3(source)
    runtime = source / "runtime"
    change = prepare.change
    memory = runtime / "NativeCodeMemory.c"
    # No second address-space reservation when the library is opened.
    change(memory, "__attribute__((constructor)) static void reserve_low_arena(void)",
           "static void reserve_low_arena(void)")
    guest = runtime / "NativeGuest.m"
    mapping = "static void *guest_mmap(void *address, size_t size, int prot, int flags, int fd, off_t offset) {"
    change(guest, mapping, """#if GLADIOS_GODOT_MONO
#include "DeckGodotMono.inc"
#include "DeckGodotExports.inc"
#endif
""" + mapping + """
#if GLADIOS_GODOT_MONO
    flags = DeckGodotMapFlags(prot, flags, fd, offset);
#endif""")
    running = '            startup_begin("the app is running its own startup",0);'
    change(guest, running, running + """
#if GLADIOS_GODOT_MONO
            DeckPrepareGodotMono();
#endif""")
    # Validate the file descriptor that the loader actually consumes. The
    # signed profiles still use their original host-side fingerprints.
    change(runtime / "GuestImage.c", '    GuestImage staged = {0};', '''    extern bool DeckMacCheckImage(const char *, FILE *);
    if (!DeckMacCheckImage(path, f)) {
        fclose(f);
        return fail(error, error_size, "Steam image changed");
    }
    GuestImage staged = {0};''')
    change(guest, '    void *handle=dlopen(path,mode);', '''    if ([native_profile_identifier isEqualToString:@"steam-macos"] &&
        ((strncmp(path,"/System/Library/",16) && strncmp(path,"/usr/lib/",9)) ||
         strstr(path,"/../") || strstr(path,"/./")))
        return refuse_dlopen(shown,"not a verified Steam image or system library");
    void *handle=dlopen(path,mode);''')
    code = guest.read_text()
    start = code.index("    // An arena an enabler provided earlier:")
    end = code.index("    if (!arena_ready) {", start)
    change(guest, code[start:end], """    extern bool DeckUseHostPool(NativeCodeMemory *, size_t);
    if (local || external || signed_backend || jit_probe || pool_size) goto done;
    startup_begin("using GLaDiOS execution memory",0);
    arena_ready=DeckUseHostPool(&guest.arena,total);
""")
    # iOS exports aborting implementations for some desktop shell calls.
    # A phone has no shell or external desktop client to launch. Keep these
    # decisions local to the guest, including the system(NULL) probe.
    start = code.index("static int guest_system(const char *command) {")
    end = code.index("// The runtime spawning its own executable", start)
    change(guest, code[start:end], """static int guest_system(const char *command) {
    if (!command) return 0;
    errno = ENOSYS;
    return -1;
}
static FILE *guest_popen(const char *command, const char *mode) {
    errno = ENOSYS;
    return NULL;
}
""")
    change(guest, "int result=posix_spawn(pid,path,actions,attributes,argv,envp);",
           "int result=ENOSYS;")
    change(guest, "static void guest_quick_exit(int code) {",
           "static void guest_quick_exit(int code) {\n    if (deckInVirtualFork) deckReexecAbortVirtualFork();")
    change(guest, "static void guest_exit(int code) {",
           "static void guest_exit(int code) {\n    if (deckInVirtualFork) deckReexecAbortVirtualFork();")
    change(guest, "static void guest_abort(void) {",
           "static void guest_abort(void) {\n    if (deckInVirtualFork) deckReexecAbortVirtualFork();")
    change(guest, "        size_t order[GL_MAX_LIBRARIES], ordered=gl_initialization_order(&carried,order);",
           """        bool reexec_enabled = full_startup && !gp_active() && !signed_image.active &&
            [native_profile_identifier isEqualToString:@"steam-macos"];
        if (reexec_enabled) deckReexecPrepare(&guest.image, guest.slide, &carried);
        size_t order[GL_MAX_LIBRARIES], ordered=gl_initialization_order(&carried,order);""")
    change(guest,
           "            int result=((int (*)(int,const char **,const char **,const char **))(guest.image.entry+guest.slide))(argc,argv,env,apple);",
           """            int result = 0;
            char **reexec_owned_argv = NULL;
            for (;;) {
                result=((int (*)(int,const char **,const char **,const char **))(guest.image.entry+guest.slide))(argc,argv,env,apple);
                int next_argc = 0;
                char **next_argv = NULL;
                char **next_envp = NULL;
                if (!reexec_enabled || !deckReexecTakePending(&next_argc, &next_argv, &next_envp)) break;
                uint32_t retiring_gen = atomic_load(&deckReexecGen);
                deckReexecSetPendingFlag(false);
                deckReexecInvalidateTimers();
                void (*stop_links)(void) = (void (*)(void))dlsym(RTLD_DEFAULT, "DeckStopAllDisplayLinks");
                void (*stop_audio)(void) = (void (*)(void))dlsym(RTLD_DEFAULT, "DeckStopAllAudioUnits");
                void (*reset_hid)(void) = (void (*)(void))dlsym(RTLD_DEFAULT, "DeckResetHID");
                void (*prep_appkit)(void) = (void (*)(void))dlsym(RTLD_DEFAULT, "DeckPrepareAppKitForReexec");
                if (stop_links) stop_links();
                if (stop_audio) stop_audio();
                if (reset_hid) reset_hid();
                if (prep_appkit) prep_appkit();
                if (!deckReexecDrainThreads(retiring_gen, 2000)) {
                    LOG("[reexec] aborting re-exec: guest threads did not exit in time\\n");
                    deckFreeStringArray(next_argv);
                    deckFreeStringArray(next_envp);
                    break;
                }
                ng_operator_new_begin_reexec();
                deckReexecClearAtexit(retiring_gen);
                deckReexecRestoreSections();
                if (next_envp) {
                    deckApplyEnvironList(next_envp, true);
                    deckFreeStringArray(next_envp);
                }
                unsetenv("GAMEMAKER_EXEC_NOTIFY_PIPE");
                uint32_t next_gen = deckReexecAdvanceGen();
                extern void DeckMacRuntimeIssue(int32_t, int32_t);
                DeckMacRuntimeIssue(13, (int32_t)next_gen);
                deckFreeStringArray(reexec_owned_argv);
                reexec_owned_argv = next_argv;
                argc = next_argc;
                argv = (const char **)next_argv;
                NSMutableArray *next_args = [NSMutableArray arrayWithCapacity:(NSUInteger)argc];
                for (int i = 0; i < argc; i++) {
                    NSString *arg = [NSString stringWithUTF8String:argv[i]]
                        ?: [NSString stringWithCString:argv[i] encoding:NSISOLatin1StringEncoding]
                        ?: @"";
                    [next_args addObject:arg];
                }
                guest_arguments = [next_args copy];
                ng_operator_new_end_reexec();
                LOG("[reexec] entering generation=%u argc=%d\\n", next_gen, argc);
                bool init_ok = true;
                for (size_t n = 0; n < ordered; n++) {
                    GuestLibrary *library = &carried.libraries[order[n]];
                    if (!run_initializers(&library->image, library->slide, library->install_name, argc, argv, env, apple)) {
                        init_ok = false;
                        break;
                    }
                }
                if (init_ok) {
                    for (uint64_t i = 0; i < guest.image.initializer_count; i++) {
                        uintptr_t function = (uintptr_t)gi_placed_initializer(&guest.image, guest.slide, i);
                        if (!inside((void *)function, 4) || (function & 3)) { init_ok = false; break; }
                        ((void (*)(int,const char **,const char **,const char **))function)(argc, argv, env, apple);
                    }
                }
                if (!init_ok) { result = 1; break; }
            }""")
    change(guest, "static void *hook(const char *name) {", """#include "DeckImageList.inc"
#include "DeckComputerName.h"
#include "DeckReexec.inc"
static void *hook(const char *name) {
    if (!gp_active() && [native_profile_identifier isEqualToString:@"steam-macos"]) {
        void *reexec = DeckReexecHook(name);
        if (reexec) return reexec;
    }
    if ([native_profile_identifier isEqualToString:@"steam-macos"]) {
        if (!strcmp(name,"SCDynamicStoreCopyComputerName")) return (void *)DeckCopyComputerName;
        if (!strcmp(name,"CFBundleGetBundleWithIdentifier")) return (void *)DeckGraphicsBundle;
        if (!strcmp(name,"CFBundleGetFunctionPointerForName")) return (void *)DeckGraphicsFunction;
        if (!strcmp(name,"_dyld_image_count")) return (void *)DeckImageCount;
        if (!strcmp(name,"_dyld_get_image_header")) return (void *)DeckImageHeader;
        if (!strcmp(name,"_dyld_get_image_name")) return (void *)DeckImageName;
        if (!strcmp(name,"_dyld_get_image_vmaddr_slide")) return (void *)DeckImageSlide;
    }
    if (DeckIsHades()) {
        void *binding = DeckHadesImport(name);
        if (binding) return binding;
    }""")
    # Keep the original syscall first. A differently cased name is a
    # compatibility fallback for reads, never a second write target.
    change(guest, "static bool case_insensitive_files;",
           'static bool case_insensitive_files;\n#include "DeckCaseVolume.inc"')
    adapters = '        dispatch_process_block=dlsym(RTLD_DEFAULT,"AKDispatchProcessBlock");'
    change(guest, adapters, "        DeckInstallGameAdapters();\n" + adapters)
    paths = runtime / "GuestPaths.c"
    shutil.copy(LAB / "DeckCaseRoot.inc", runtime)
    change(paths, "static int real_exists(", '#include "DeckCaseRoot.inc"\n\nstatic int real_exists(')
    change(paths, "for (size_t start = 0; start < total;)",
           """size_t root = deckReadStart(path);
    bool confined = root && files == &real_files;
    for (size_t start = root; start < total;)""")
    search = "                Search search = {out + start, length, {0}, 0};"
    change(paths, search, "                if (confined && !deckReadTarget(directory)) return false;\n" + search)
    change(paths, "    return changed;", "    return changed && (!confined || deckReadTarget(out));")
    placed = "gl_placed(set,caller?&caller->image:&guest.image,caller?caller->path:guest.path,path,&index)"
    change(guest, f"    if ({placed}) {{", f"""    char corrected[PATH_MAX];
    if ({placed} ||
        (case_insensitive_files && DeckCaseLibrary(NULL,path,corrected,sizeof corrected) &&
         gl_placed(set,NULL,NULL,corrected,&index) && index)) {{""")
    # Keep the verified executable and its hash keys in POSIX form. Only
    # NSBundle and CFBundle present the alternate spelling to the runner.
    bundle = "            guest_bundle=[NSBundle bundleWithPath:bundle_path];"
    change(guest, bundle, """            if (DeckUseRunnerBundleAlias(bundle_path.fileSystemRepresentation))
                bundle_path = [bundle_path substringFromIndex:8];
""" + bundle)
    for lookup in ("case_variant(path,found,sizeof found)", "case_variant_at(directory,path,found,sizeof found)"):
        change(guest, "    if (fd<0 && !(flags&O_CREAT) && " + lookup,
               """    const int readOptions = O_CLOEXEC | O_DIRECTORY | O_NOCTTY | O_NOFOLLOW | O_NOFOLLOW_ANY | O_NONBLOCK;
    if (fd<0 && (flags & ~readOptions) == O_RDONLY && """ + lookup)
    change(guest, """    bool creates=mode && (strchr(mode,'w') || strchr(mode,'a'));
    if (!file && !creates && case_variant(""",
           """    if (!file && (!strcmp(mode,"r") || !strcmp(mode,"rb") || !strcmp(mode,"re") ||
                  !strcmp(mode,"rbe") || !strcmp(mode,"reb")) && case_variant(""")
    change(guest, "    if (result && case_variant(path,found,sizeof found) && !(result=access(found,mode)))",
           "    if (result && (mode==F_OK || mode==R_OK) && case_variant(path,found,sizeof found) && !(result=access(found,mode)))")
    # Missing optional private libraries must not be mapped to the system
    # by their last component. Libraries present in the graph still use
    # the normal loader and the verified-file checks above.
    change(guest, '#include "GuestLink.h"', '#include "GuestLink.h"\n#include "DeckOptionalDylib.h"')
    carried = "        if (gl_carried(set,image,image_path,image->dylibs[i])) continue;"
    change(guest, carried, carried + """
        if ([native_profile_identifier isEqualToString:@"steam-macos"] && DeckOptionalDylib(image, i)) {
            handles[i] = ABSENT_LIBRARY;
            continue;
        }""")
    binder = "    const GuestBinder *binder = context;"
    change(guest, binder, binder + """
    if (binder && DeckAbsentDylib(binder->image, binder->host, ABSENT_LIBRARY, ordinal) &&
        [native_profile_identifier isEqualToString:@"steam-macos"]) {
        *value = 0;
        return weak;
    }""")
    # libobjc can export this legacy data symbol at absolute zero. Only
    # accept a null result if the named library's own lookup succeeded.
    lookup = '    if (!pointer && host && !absent) pointer=dlsym(host,name);'
    change(guest, lookup, """    if (!pointer && host && !absent) {
        const char *library = binder->image->dylibs[ordinal-1];
        bool vtable = !weak && !lazy && !strcmp(symbol, "__objc_empty_vtable") &&
            library && !strcmp(library, "/usr/lib/libobjc.A.dylib") &&
            [native_profile_identifier isEqualToString:@"steam-macos"];
        if (vtable) (void)dlerror();
        if (library && name[0] == 'g' && name[1] == 'l' && DeckSystemGLPath(library) &&
            [native_profile_identifier isEqualToString:@"steam-macos"]) {
            if (binder->image == &guest.image) pointer = DeckRunnerGLBinding(library, name, guest_bundle);
            if (!pointer) pointer = DeckWindowOverride(name);
        }
        if (!pointer) pointer=dlsym(host,name);
        if (vtable && !pointer && !dlerror()) { *value=0; return true; }
    }""")
    # Dynamic OpenGL loaders must see the same default framebuffer and
    # shader semantics as linked applications. Keep placed libraries first.
    mapped = '    NSString *target=mapped_library(@(path));'
    change(guest, mapped, """    if ([native_profile_identifier isEqualToString:@"steam-macos"] &&
        DeckSystemGLPath(path)) return &deckWindowGLHandle;
""" + mapped)
    query = "    void *value = name ? hook(name) : NULL;"
    change(guest, query, """    if (handle == &deckWindowGLHandle) {
        (void)dlerror();
        void *function = DeckWindowBinding(name);
        if (!function) snprintf(guest_dl_error, sizeof guest_dl_error, "OpenGL entry unavailable");
        return function;
    }
""" + query)
    close = "static int guest_dlclose(void *handle) {"
    change(guest, close, close + "\n    if (handle == &deckWindowGLHandle) return 0;")
    # Avoid sending an allocation made by a guest engine's weak override
    # to the host libc++ allocator. Only affect a generic launch and keep
    # the original lookup when the client has no linked system provider.
    resolve = 'static bool resolve(const char *symbol, int ordinal, bool weak, bool lazy, uint64_t *value, void *context) {'
    change(guest, resolve, '#include "DeckCppOperators.inc"\n#include "DeckSteamStatus.inc"\n#include "DeckMonoImports.inc"\n' + resolve)
    change(guest, '''    if (!pointer && binder && gl_lookup(binder->set,binder->image,binder->path,ordinal,symbol,&own_value,NULL)) {
        *value=own_value; return true;''', '''    const char *provider = NULL;
    if (!pointer && binder && gl_lookup(binder->set,binder->image,binder->path,ordinal,symbol,&own_value,&provider)) {
        if (ordinal == BIND_SPECIAL_DYLIB_WEAK_LOOKUP && [native_profile_identifier isEqualToString:@"steam-macos"]) {
            void *linked = DeckLinkedOperator(binder,ordinal,provider,symbol);
            if (linked) own_value = (uintptr_t)linked;
        }
        if ([native_profile_identifier isEqualToString:@"steam-macos"]) {
            uint64_t bound = DeckMonoDirectImport(binder,symbol,provider,own_value);
            if (own_value && !bound && !weak) return false;
            own_value = bound;
            if (ordinal > 0) {
                bound = DeckNativeService(binder,ordinal,symbol,provider,own_value);
                if (own_value && !bound && !weak) return false;
                own_value = bound;
            }
        }
        *value=own_value; return true;''')
    adopt = '        ng_operator_new_adopt(own[0],own[1],own[2],own[3],own[4]);'
    change(guest, adopt,
           '        if (full_startup && !gp_active() && !signed_image.active && [native_profile_identifier isEqualToString:@"steam-macos"])\n'
           '            ng_operator_new_enable_reexec_tracking();\n'
           '        if (![native_profile_identifier isEqualToString:@"steam-macos"] || DeckSharesMainOperators(&guest.image))\n'
           '    ' + adopt)
    op_header = runtime / "GuestOperatorNew.h"
    change(op_header,
           "void ng_operator_new_adopt(void *new_function, void *new_array, void *new_nothrow,\n"
           "                           void *delete_function, void *delete_array);",
           "void ng_operator_new_adopt(void *new_function, void *new_array, void *new_nothrow,\n"
           "                           void *delete_function, void *delete_array);\n"
           "void ng_operator_new_enable_reexec_tracking(void);\n"
           "void ng_operator_new_begin_reexec(void);\n"
           "void ng_operator_new_end_reexec(void);")
    op_cpp = runtime / "GuestOperatorNew.cpp"
    change(op_cpp, "#include <unistd.h>", '#include <unistd.h>\n#include "DeckOperatorNewReexec.inc"')
    change(op_cpp, "static int function_count;", "static int function_count;\nstatic bool function_is_new[MAX_FUNCTIONS];")
    change(op_cpp, """EXPORT void *operator new(size_t size) {
    NewFunction function = guest_new.load(std::memory_order_acquire);
    return function ? function(forwarded(size)) : host_new(size, 0);
}

EXPORT void *operator new[](size_t size) {
    NewFunction function = guest_new_array.load(std::memory_order_acquire);
    return function ? function(forwarded(size)) : host_new(size, 0);
}

EXPORT void *operator new(size_t size, const std::nothrow_t &tag) noexcept {
    NothrowFunction nothrow = guest_new_nothrow.load(std::memory_order_acquire);
    if (nothrow) return nothrow(forwarded(size), &tag);
    NewFunction function = guest_new.load(std::memory_order_acquire);
    return function ? function(forwarded(size)) : host_new(size, 1);
}

EXPORT void operator delete(void *pointer) noexcept {
    if (!pointer) return;
    DeleteFunction function = guest_delete.load(std::memory_order_acquire);
    if (!function) { free(pointer); return; }
    if (!host_delete(pointer)) function(pointer);
}

EXPORT void operator delete[](void *pointer) noexcept {
    if (!pointer) return;
    DeleteFunction function = guest_delete_array.load(std::memory_order_acquire);
    if (!function) { free(pointer); return; }
    if (!host_delete(pointer)) function(pointer);
}

// The nothrow forms as libc++abi's behave when the plain ones are replaced:
// the application's own nothrow form where it has one, else its plain form.
static void *forward_new_nothrow(size_t size) { return operator new(size, std::nothrow); }
static void *forward_new_array_nothrow(size_t size) {
    NewFunction function = guest_new_array.load(std::memory_order_acquire);
    return function ? function(forwarded(size)) : host_new(size, 1);
}""", """EXPORT void *operator new(size_t size) {
    NewFunction function = guest_new.load(std::memory_order_acquire);
    if (!function) return host_new(size, 0);
    uint32_t gen = 0;
    if (!deck_op_try_enter(&gen)) return host_new(size, 0);
    void *ptr = function(forwarded(size));
    if (ptr && deck_op_track_generations.load(std::memory_order_relaxed) && !malloc_zone_from_ptr(ptr))
        deck_op_record_alloc(ptr, gen);
    deck_op_leave();
    return ptr;
}

EXPORT void *operator new[](size_t size) {
    NewFunction function = guest_new_array.load(std::memory_order_acquire);
    if (!function) return host_new(size, 0);
    uint32_t gen = 0;
    if (!deck_op_try_enter(&gen)) return host_new(size, 0);
    void *ptr = function(forwarded(size));
    if (ptr && deck_op_track_generations.load(std::memory_order_relaxed) && !malloc_zone_from_ptr(ptr))
        deck_op_record_alloc(ptr, gen);
    deck_op_leave();
    return ptr;
}

EXPORT void *operator new(size_t size, const std::nothrow_t &tag) noexcept {
    NothrowFunction nothrow = guest_new_nothrow.load(std::memory_order_acquire);
    NewFunction function = nothrow ? nullptr : guest_new.load(std::memory_order_acquire);
    if (!nothrow && !function) return host_new(size, 1);
    uint32_t gen = 0;
    if (!deck_op_try_enter(&gen)) return host_new(size, 1);
    void *ptr = nothrow ? nothrow(forwarded(size), &tag) : function(forwarded(size));
    if (ptr && deck_op_track_generations.load(std::memory_order_relaxed) && !malloc_zone_from_ptr(ptr))
        deck_op_record_alloc(ptr, gen);
    deck_op_leave();
    return ptr;
}

EXPORT void operator delete(void *pointer) noexcept {
    if (!pointer) return;
    DeleteFunction function = guest_delete.load(std::memory_order_acquire);
    if (!function) { free(pointer); return; }
    if (host_delete(pointer)) return;
    uint32_t current_gen = 0;
    if (!deck_op_try_enter(&current_gen)) return;
    bool retired = deck_op_track_generations.load(std::memory_order_relaxed) &&
                   deck_op_consume_is_retired(pointer, current_gen);
    if (!retired) function(pointer);
    deck_op_leave();
}

EXPORT void operator delete[](void *pointer) noexcept {
    if (!pointer) return;
    DeleteFunction function = guest_delete_array.load(std::memory_order_acquire);
    if (!function) { free(pointer); return; }
    if (host_delete(pointer)) return;
    uint32_t current_gen = 0;
    if (!deck_op_try_enter(&current_gen)) return;
    bool retired = deck_op_track_generations.load(std::memory_order_relaxed) &&
                   deck_op_consume_is_retired(pointer, current_gen);
    if (!retired) function(pointer);
    deck_op_leave();
}

// The nothrow forms as libc++abi's behave when the plain ones are replaced:
// the application's own nothrow form where it has one, else its plain form.
static void *forward_new_nothrow(size_t size) { return operator new(size, std::nothrow); }
static void *forward_new_array_nothrow(size_t size) {
    NewFunction function = guest_new_array.load(std::memory_order_acquire);
    if (!function) return host_new(size, 1);
    uint32_t gen = 0;
    if (!deck_op_try_enter(&gen)) return host_new(size, 1);
    void *ptr = function(forwarded(size));
    if (ptr && deck_op_track_generations.load(std::memory_order_relaxed) && !malloc_zone_from_ptr(ptr))
        deck_op_record_alloc(ptr, gen);
    deck_op_leave();
    return ptr;
}""")
    change(op_cpp, """static bool rebind_slot(uintptr_t *slot) {
    uintptr_t value = *slot & 0x00007fffffffffffULL;
    for (int i = 0; i < function_count; i++) {
        if (value != system_function[i]) continue;""",
           """static bool rebind_slot(uintptr_t *slot, bool include_new) {
    uintptr_t value = *slot & 0x00007fffffffffffULL;
    for (int i = 0; i < function_count; i++) {
        if (!include_new && function_is_new[i]) continue;
        if (value != system_function[i]) continue;""")
    change(op_cpp, """    unsigned long count = 0;
    for (uint32_t i = 0; i < header->ncmds; i++""",
           """    bool include_new = !deck_op_track_generations.load(std::memory_order_acquire) ||
                       deck_is_cxx_runtime_image(header);
    unsigned long count = 0;
    for (uint32_t i = 0; i < header->ncmds; i++""")
    change(op_cpp, "if (rebind_slot(slot + k)) count++;", "if (rebind_slot(slot + k, include_new)) count++;")
    change(op_cpp, "        system_function[function_count] = address; forwarder[function_count++] = table[i].to;",
           "        function_is_new[function_count] = (table[i].name[2] == 'n');\n"
           "        system_function[function_count] = address; forwarder[function_count++] = table[i].to;")
    change(op_cpp, "    // Every image loaded now, then each one loaded later, before its code runs.",
           "    deck_resolve_cxx_headers();\n"
           "    // Every image loaded now, then each one loaded later, before its code runs.")
    # Unity texture decoders may link both Metal and desktop GL. Resolve
    # the common graphics functions from Apple's mobile graphics framework.
    choice = '        if (!target.length) {'
    dependencies = guest.read_text()
    start = dependencies.index("static void open_dependencies(")
    index = dependencies.index(choice, start)
    old = dependencies[start:index]
    change(guest, old, old + """
        if ([native_profile_identifier isEqualToString:@"steam-macos"] &&
            [original hasPrefix:@"/System/Library/Frameworks/OpenGL.framework/"] &&
            [original.lastPathComponent isEqualToString:@"OpenGL"]) {
            target = @"/System/Library/Frameworks/OpenGLES.framework/OpenGLES";
        }
""")
    end = "    *value=(uintptr_t)pointer; return pointer || weak;"
    change(guest, end, """    if (pointer && named && !absent && !gsv_enabled() &&
        [native_profile_identifier isEqualToString:@"steam-macos"]) {
        extern void *DeckModLogImport(const char *, const char *, void *);
        pointer = DeckModLogImport(binder->path, name, pointer);
    }
""" + end)
    # Coherent GT imports legacy Security APIs at launch. Only supply missing
    # strong bindings from the named host library, after regular resolution.
    # Keep diagnostics limited to any remaining unresolved interface name.
    unresolved = '    if (!pointer && !weak) LOG("[native] unresolved'
    change(guest, unresolved, '''    if (!pointer && !weak && named && host && !absent &&
        [native_profile_identifier isEqualToString:@"steam-macos"]) {
        extern void *DeckCoherentSecurity(const char *, const char *, const char *);
        pointer = DeckCoherentSecurity(binder->path, binder->image->dylibs[ordinal-1], name);
    }
    if (!pointer && !weak && [native_profile_identifier isEqualToString:@"steam-macos"]) {
        extern void DeckMacMissingImport(const char *);
        DeckMacMissingImport(name);
    }
''' + unresolved)
    # Runtime failures can occur before the game's event loop can show
    # an error. Observe only the original API result and the numeric errno.
    start_lookup = "static void *guest_dlsym(void *handle, const char *name) {"
    change(guest, start_lookup, '#include "DeckManaged.inc"\n' + start_lookup)
    change(guest, "        value = placed_symbol(slot,index,name,first);",
           """        value = placed_symbol(slot,index,name,first);
        if ([native_profile_identifier isEqualToString:@"steam-macos"])
            value = DeckManagedEntry(name,value);""")
    start_failure = "        int code=errno; static atomic_uint failures;"
    change(guest, start_failure, start_failure + """
        if ([native_profile_identifier isEqualToString:@"steam-macos"]) {
            extern void DeckMacRuntimeIssue(int32_t, int32_t);
            static atomic_bool reported, reserved;
            if ((prot & PROT_EXEC) && (code == EACCES || code == EPERM) &&
                !atomic_exchange(&reported, true)) DeckMacRuntimeIssue(2, code);
            if ((flags & MAP_JIT) && !atomic_exchange(&reserved, true)) DeckMacRuntimeIssue(6, code);
        }""")
    # A TXM-prepared host JIT pool can hold non-zero probe bytes on every
    # page (e.g. prepare_memory_region). Zero-fill unstaged demand-zero
    # data pages for every profile, including built-in ports and carried
    # libraries, not only the generic steam-macos path.
    change(guest, '#include "NativeGuest.h"', '#include "NativeGuest.h"\n#include "DeckZeroFill.h"')
    change(guest, "    size_t signed_pages_skipped=0;", "    size_t signed_pages_skipped=0, cleared=0;")
    change(guest, "        if(!page->bytes) continue;", """        if (!page->bytes) {
            if (!DeckZeroFill(page, &guest.arena, (size_t)(page->address-guest.base), &cleared)) goto done;
            continue;
        }""")
    page = "            GMPage *page=&library->image.memory.pages[j];"
    change(guest, page, page + """
            if (!DeckZeroFill(page, &guest.arena, (size_t)(page->address-base+library_offset[k][i]),
                              &cleared)) goto done;""")
    done = "    if(gsv_enabled() && !gsv_code_alias(guest.arena.executable,guest.arena.writable,guest.arena.size)) {"
    change(guest, done, """    DeckMacRuntimeIssue(3, (int32_t)cleared);
""" + done)
    # Record a filtered diagnostic in the preprocessor already installed
    # by NativeGuest. Keep its existing allocation guard and recursion guard.
    allocation = '                    if (![error.name getCString:name maxLength:sizeof name encoding:NSUTF8StringEncoding])'
    change(guest, allocation, """                    extern void DeckMacObserveException(NSException *);
                    DeckMacObserveException(error);
""" + allocation)
    # The app is launched by SpringBoard. Set adapter options without
    # changing the host process arguments.
    translation = source / "translation"
    # The product samples presentation times only on request. Do not enable
    # the stand-alone frame logger, GPU readback or command-buffer tracing.
    metal = translation / "Metal"
    shutil.copy(LAB / "DeckInput.h", metal)
    shutil.copy(LAB / "Adapters/DeckFrameClock.m", metal)
    change(metal / "Devices.m", "    AKInstallMetalPresentationDiagnostics(device);", "")
    kit = translation / "AppKit"
    # Keep alerts, desktop bounds and guest windows in the scene that
    # owns this launch, including when an external display is connected.
    shutil.copy(LAB / "Adapters/DeckLaunchScene.h", kit)
    for path in (kit / "AppKit.m", kit / "Alerts.m"):
        change(path, '#import "AppKit.h"', '#import "AppKit.h"\n#import "DeckLaunchScene.h"')
        text = path.read_text()
        if text.count("UIApplication.sharedApplication.connectedScenes") != 2:
            raise ValueError("Mac window scene lookup changed")
        path.write_text(text.replace("UIApplication.sharedApplication.connectedScenes", "DeckPlayerScenes()"))
    change(kit / "AppKit.m", "UIWindowScene *scene = notedScene;", "UIWindowScene *scene = DeckPlayerScenes().firstObject;")
    shutil.copy(LAB / "Adapters/DeckHadesApp.h", kit)
    for path in (kit / "AppKit.m", kit / "Nibs.m"):
        change(path, '#import "AppKit.h"', '#import "AppKit.h"\n#import "DeckHadesApp.h"')
    change(kit / "AppKit.m", "dispatch_once(&once, ^{ NSApp = [self new]; });",
           "dispatch_once(&once, ^{ NSApp = [DeckApplicationClass(self) new]; });")
    change(kit / "Nibs.m", '    else if([type isEqual:@"NSCustomObject"]) {',
           '''    else if ([type isEqual:@"NSClassSwapper"]) {
        value = DeckHadesDelegate([self field:@"NSClassName" at:index],
                                  [self field:@"NSOriginalClassName" at:index]);
        if (!value) self.failed = YES;
    } else if([type isEqual:@"NSCustomObject"]) {''')
    for file, flag in ((guest, "case-insensitive-files"),
                       (translation / "AppKit/AppKit.m", "appkit-event-monitors"),
                       (translation / "Metal/ManagedStorage.m", "metal-managed-storage")):
        change(file, f'[NSProcessInfo.processInfo.arguments containsObject:@"--{flag}"]', "YES")
    change(source / "tools/build_shims.py", '"-O1", "-g", "-fobjc-arc"',
           '"-O2", "-g0", "-DIDECK_RELEASE=1", "-ffile-prefix-map="+ROOT+"=/build", "-fobjc-arc"')
    curl = source / "tools/build_curl.sh"
    change(curl, "-O2 -g -fvisibility=default", "-O2 -g0 -fvisibility=default")
    change(curl, '-j"$(sysctl -n hw.ncpu)"', "-j6")
    change(curl, '[ -f "$ARCHIVE" ] || curl -sL --fail -o "$ARCHIVE" "https://curl.se/download/curl-$CURL_VERSION.tar.xz"',
           '[ -f "$ARCHIVE" ] || exit 1')


def compile_engine(source: Path, dest: Path, simulator: bool, *, steam_usb=False,
                   godot_core: Path | None = None) -> None:
    sdk = "iphonesimulator" if simulator else "iphoneos"
    target = "arm64-apple-ios18.0" + ("-simulator" if simulator else "")
    tools = ["xcrun", "--sdk", sdk]
    sdkroot = subprocess.check_output(tools + ["--show-sdk-path"], text=True).strip()
    base = ["-target", target, "-isysroot", sdkroot]
    if godot_core is not None:
        base.append("-DGLADIOS_GODOT_MONO=1")
    runtime = source / "runtime"
    objects = source / "objects"
    objects.mkdir()
    files = sorted(f for f in runtime.iterdir() if f.suffix in (".m", ".S", ".c", ".cpp"))
    files.extend((LAB / "DeckRuntime.m", LAB / "DeckSteamPacks.m", LAB / "DeckMacInspect.m", LAB / "DeckCLRHost.m", LAB / "DeckMonoHost.m"))

    files.append(LAB / "Adapters/DeckMacSpatial.m")
    if steam_usb:
        from steam_usb_api import emit
        emit(runtime / "DeckSteamExports.inc")
        files.append(LAB / "DeckSteamUSB.m")
        base.append("-DGLADIOS_MAC_STEAM_USB=1")
    else:
        files.append(LAB / "DeckGameClient.m")
        base.append("-DGLADIOS_MAC_GAME_CLIENT=1")

    def compile_one(file):
        obj = objects / (file.name + ".o")
        options = {".m": ["-fobjc-arc", "-std=gnu11"], ".c": ["-std=gnu11"], ".cpp": ["-std=gnu++17"]}
        subprocess.run([*tools, "clang", *base, "-O2", "-g0", "-DTOLKARA_INTEGRATED_AUTH=0",
                        "-DDECK_BG3=0", "-DIDECK_RELEASE=1", "-ffile-prefix-map=" + str(source) + "=/build",
                        "-ffile-prefix-map=" + str(ROOT) + "=/ideck", "-I", runtime, "-I", LAB,
                        "-I", source / "translation/Metal", *options.get(file.suffix, []),
                        "-c", file, "-o", obj], check=True)
        return obj

    with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
        inputs = list(pool.map(compile_one, files))
    if godot_core is not None:
        inputs.append(godot_core)
    widgets = objects / "DeckHadesWidgets.o"
    subprocess.run([*tools, "swiftc", "-target", target, "-sdk", sdkroot, "-O", "-parse-as-library",
                    "-emit-object", LAB / "DeckHadesWidgets.swift", "-o", widgets], check=True)
    subprocess.run([*tools, "clang++", *base, "-dynamiclib", "-install_name", "@rpath/" + ENGINE,
                    *([] if steam_usb else ["-Wl,-exported_symbol,_DeckBindGameClient"]),
                    "-Wl,-exported_symbol,_DeckMacRun", "-Wl,-exported_symbol,_DeckBindSteamPacks",
                    "-Wl,-exported_symbol,_DeckMacInspect", "-Wl,-exported_symbol,_DeckMacInspectLibraries", "-Wl,-exported_symbol,_DeckMacRunTrial",
                    "-Wl,-exported_symbol,_DeckMacImportIssue", "-Wl,-exported_symbol,_DeckMacRunPlan", "-Wl,-exported_symbol,_DeckMacRunProduct",
                    "-Wl,-dead_strip", "-Wl,-rpath,@loader_path",
                    *inputs, widgets, "-L" + sdkroot + "/usr/lib/swift", "-framework", "SwiftUI",
                    "-lobjc", "-framework", "Foundation", "-framework", "CoreFoundation", "-framework", "CoreGraphics",
                    "-framework", "UIKit", "-framework", "Metal", "-framework", "GameController",
                    "-framework", "QuartzCore", *([] if simulator else ["-framework", "MetalFX"]),
                    "-framework", "Security", "-lz", "-o", dest], check=True)


def build(cache: Path, output: Path, simulator=False, *, steam_usb=False) -> None:
    source = output / "upstream"
    prepare.sources(cache, source, distribution=True)
    configure(source)
    out = output / "product"
    prepare.build_adapters(source, out, simulator)
    frameworks = out / "Frameworks"
    resources = out / "Guest"
    if ({f.name for f in frameworks.iterdir()} != ADAPTERS or
            {f.name for f in resources.iterdir()} != RESOURCES - {"NOTICE.md"} or
            any(f.is_symlink() or not f.is_file() for f in (*frameworks.iterdir(), *resources.iterdir()))):
        raise ValueError("Mac 运行环境的文件清单有变化。")
    core = None if simulator else godot_mono.build(cache, source, resources / "ThirdParty.txt")
    compile_engine(source, frameworks / ENGINE, simulator, steam_usb=steam_usb, godot_core=core)
    for file in sorted(frameworks.iterdir()):
        subprocess.run(["xcrun", "strip", "-S", "-x", file], check=True)
        if any(marker in file.read_bytes() for marker in (b"DeckLabPress", b"DeckLabClick", b"DeckStartPacks",
                                                          b"DeckLabWindow", b"DeckTakeFrameRequest")):
            raise ValueError(f"Mac 正式版不应包含调试接口 {file.name}")
    shutil.copy(source / "NOTICE.md", resources / "NOTICE.md")
    resources.rename(out / "MacRuntime")
    if not simulator:
        unpack_clr(cache / CLR_PACKAGE, out)
        mono_build.build(cache, out)
    validate(out)


if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", type=Path, required=True)
    parser.add_argument("--offline", action="store_true")
    parser.add_argument("--output", type=Path)
    parser.add_argument("--mac-steam-usb", action="store_true")
    args = parser.parse_args()
    resolve(args.cache, args.offline)
    if args.output:
        build(args.cache, args.output.resolve(), steam_usb=args.mac_steam_usb)
