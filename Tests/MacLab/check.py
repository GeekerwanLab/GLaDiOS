"""Native arm64 host tests using only synthetic data and pinned MIT fixtures."""
from pathlib import Path
import os
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "Tools/MacLab"))
import prepare
import product
from run import WORK


def window_content(source: Path) -> None:
    # Exercise the pinned methods without creating UIApplication or a
    # native window. Only the fixture host replaces the connected scene.
    kit = (source / "translation/AppKit/AppKit.m").read_text()

    def section(begin, end):
        start = kit.index(begin)
        return kit[start:kit.index(end, start)]

    header = (source / "translation/AppKit/AppKit.h").read_text()
    types = header[header.index("typedef NS_ENUM(NSUInteger, NSEventType)"):
                   header.index("typedef NS_OPTIONS(NSUInteger, NSEventModifierFlags)")]
    (source / "Events.inc").write_text(types)
    start = header.index("- (void)keyDown:(NSEvent *)e;")
    (source / "MouseDeclarations.inc").write_text(header[start:header.index("@end", start)])
    (source / "MouseMethods.inc").write_text(section("#define PASS(sel)", "@end"))
    (source / "WindowEvents.inc").write_text(section("- (void)sendEvent:(NSEvent *)e {", "@end"))
    events = section("- (void)ak_drain {", "- (void)stop:")
    events += section("- (void)postEvent:(NSEvent *)e atStart:", "- (NSEvent *)nextEventMatchingMask:")
    (source / "ApplicationEvents.inc").write_text(events)
    views = (source / "translation/AppKit/DeckViews.m").read_text()
    (source / "ViewLogic.inc").write_text(views.removeprefix('#import "DeckViews.h"'))
    link, = [line for line in header.splitlines() if line.endswith(" NSResponder *nextResponder;")]
    (source / "ResponderContent.inc").write_text(link + "\n")
    (source / "WindowRoot.inc").write_text(section("@interface NSWindow (ContentLayer)", "@end") + "@end\n")
    view = section("- (instancetype)initWithFrame:(NSRect)frame {", "- (void)setHidden:(BOOL)hidden {")
    view += section("- (void)setFrame:(NSRect)f {", "// This view or one above")
    view += section("- (void)resizeSubviewsWithOldSize:", "- (NSView *)superview {")
    view += section("- (void)ak_geometryChanged {", "- (BOOL)isFlipped {")
    view += section("- (NSView *)superview {", "- (NSArray<NSTrackingArea *> *)trackingAreas {")
    view += section("- (NSArray<NSTrackingArea *> *)trackingAreas {", "- (void)addTrackingArea:")
    (source / "ViewContent.inc").write_text(view)
    start = kit.index("@implementation NSWindow {")
    window = kit[kit.index("\n", start):kit.index("+ (BOOL)ak_hasExited:", start)]
    window += section("- (instancetype)initWithContentRect:(NSRect)r styleMask:(NSUInteger)m "
                      "backing:(NSUInteger)b defer:(BOOL)d screen:", "- (void)ak_applyWindowAppearance {")
    window += section("- (void)setContentSize:(NSSize)size {", "- (CGFloat)backingScaleFactor {")
    window += section("- (void)ak_notify:(NSString *)name selector:", "- (void)ak_logLayers")
    window += section("- (NSResponder *)firstResponder {", "- (UIView *)ak_hostView {")
    window += section("- (void)ak_contentLayerChanged {", "- (void)ak_hostBoundsChanged:(CGRect)b {")
    window += "- (void)attachHost:(FixtureHost *)host {\n    _host = host;\n"
    window += section("        [self ak_applyWindowAppearance];", "        if(AKWindowInputDiagnostics())")
    (source / "WindowContent.inc").write_text(window + "}\n")


def main():
    subprocess.run([sys.executable, "-B", str(ROOT / "Tests/MacLab/test_steam_usb.py")],
                   cwd=ROOT, check=True, timeout=45)
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        source = folder / "src"
        prepare.sources(WORK / "archives", source)

        def execute(binary, *arguments):
            # None of these fixtures launch a guest or wait for a device.
            # A blocked read or a loader failure must not hang the test suite.
            subprocess.run(["./" + binary, *arguments], cwd=source, check=True, timeout=30)

        common = ["xcrun", "--sdk", "macosx", "clang", "-arch", "arm64", "-Wall", "-Wextra",
                  "-Werror", "-O1", "-Iruntime", "-I" + str(prepare.LAB)]
        controller = source / "translation/GameController"
        subprocess.run(common + ["-fobjc-arc", "-framework", "Foundation", "-dynamiclib",
                       "-Itranslation/AKSupport", "translation/AKSupport/AKSupport.m", controller / "GameController.m",
                       *(controller / "ldflags").read_text().split(), "-o", "controller.dylib"], cwd=source, check=True)
        subprocess.run(common + ["-fobjc-arc", "-framework", "Foundation", "-framework", "GameController",
                       ROOT / "Tests/MacLab/GameController.m", "-o", "controller"], cwd=source, check=True)
        execute("controller")
        subprocess.run(common + [str(ROOT / "Tests/MacLab/ZeroFill.c"), "-o", "zero-fill"], cwd=source, check=True)
        execute("zero-fill")
        subprocess.run(common + [str(ROOT / "Tests/MacLab/GLBuffer.c"), "-o", "gl-buffer"], cwd=source, check=True)
        execute("gl-buffer")
        subprocess.run(common + ["-fobjc-arc", "-framework", "Foundation", ROOT / "Tests/MacLab/GodotMono.m",
                       "-o", "godot-mono"], cwd=source, check=True)
        execute("godot-mono")
        for test in ("tests/test_fixups.c", str(ROOT / "Tests/MacLab/ClassicRebases.c"),
                     str(ROOT / "Tests/MacLab/BundleImage.c"), str(ROOT / "Tests/MacLab/DebugImage.c")):
            subprocess.run(common + ["runtime/GuestMemory.c", "runtime/GuestImage.c",
                           "runtime/GuestFixups.c", test, "-o", "relocations"], cwd=source, check=True)
            execute("relocations")

        subprocess.run(common + ["-fobjc-arc", "-framework", "Foundation", "runtime/GuestMemory.c",
                       "runtime/GuestImage.c", "runtime/GuestLink.c", str(prepare.LAB / "DeckMacInspect.m"),
                       str(ROOT / "Tests/MacLab/ImageSeal.m"), "-o", "seal"], cwd=source, check=True)
        for mode in ("valid", "changed", "replaced", "link", "hardlink", "parent", "standalone"):
            execute("seal", mode)
        print("PASS: Mac loader root alias, file binding, changes and links")

        bundle = source / "graph/Demo.app/Contents"
        libs = bundle / "Frameworks"
        libs.mkdir(parents=True)
        (bundle / "MacOS").mkdir()
        (source / "main.c").write_text("int main(void) { return 1; }")
        (source / "support.c").write_text("int support(void) { return 2; }")
        (source / "player.c").write_text("extern int support(void); int player(void) { return support(); }")
        subprocess.run(common + ["main.c", "-o", bundle / "MacOS/Example"], cwd=source, check=True)
        subprocess.run(common + ["-dynamiclib", "support.c", "-install_name", "@loader_path/Support.dylib",
                                  "-o", libs / "Support.dylib"], cwd=source, check=True)
        subprocess.run(common + ["-dynamiclib", "player.c", libs / "Support.dylib",
                                  "-install_name", "@rpath/Player.dylib", "-o", libs / "Player.dylib"],
                       cwd=source, check=True)
        plugins = bundle / "PlugIns"
        plugins.mkdir()
        subprocess.run(common + ["-dynamiclib", "support.c", "-install_name", "@rpath/libNeighbor.dylib",
                                  "-o", plugins / "libNeighbor.dylib"], cwd=source, check=True)
        subprocess.run(common + ["-dynamiclib", "player.c", plugins / "libNeighbor.dylib",
                                  "-o", plugins / "libFilters.dylib"], cwd=source, check=True)
        execute("seal", "graph")
        print("PASS: supplemental Mach-O graph, transitive dependencies and out-of-bundle links")

        # Compare explicit optional and required load commands for the
        # same paths. The linker keeps the references even without calls.
        optional = source / "Optional.app/Contents"
        libraries = optional / "Frameworks"
        executables = optional / "MacOS"
        libraries.mkdir(parents=True)
        executables.mkdir()
        codec = libraries / "libCodec.dylib"
        parent = libraries / "libParent.dylib"
        outside = source / "libOutside.dylib"

        def link(*args):
            subprocess.run(common + list(args), cwd=source, check=True)

        window_content(source)
        link("-fobjc-arc", "-I.", "-framework", "Foundation", "-framework", "QuartzCore",
             "-framework", "CoreGraphics", ROOT / "Tests/MacLab/WindowContent.m", "-o", "window-content")
        execute("window-content")

        for output, name in ((codec, "@rpath/libCodec.dylib"), (outside, str(outside))):
            link("-dynamiclib", "support.c", "-install_name", name, "-o", output)
        link("-dynamiclib", "player.c", "-weak_library", codec,
             "-install_name", "@rpath/libParent.dylib", "-o", parent)
        for name, args in (("Weak", ["-weak_library", codec]), ("Strong", [codec]),
                           ("Nested", [parent]), ("Mixed", [parent, codec]),
                           ("Absolute", ["-weak_library", outside]), ("AbsoluteStrong", [outside])):
            link("main.c", *args, "-Wl,-rpath,@executable_path/../Frameworks",
                 "-o", executables / name)
        link("-fobjc-arc", "-framework", "Foundation", "runtime/GuestMemory.c", "runtime/GuestImage.c",
             "runtime/GuestLink.c", prepare.LAB / "DeckMacInspect.m", ROOT / "Tests/MacLab/OptionalImages.m",
             "-o", "optional-images")
        execute("optional-images")

        # Use the reference project's synthetic callers against our own
        # adapter. The reference tests also check the unrecognized cases.
        prepare.unpack(prepare.fetch(WORK / "archives", "macref.tar.gz"), source, ("tools/test_reservations.m",))
        original = (source / "tools/test_reservations.m").read_text()
        fixture = original[original.index("#include <assert.h>"):].replace("ShimTestMmap", "DeckGuestMap")
        (source / "spans.m").write_text("""#import <Foundation/Foundation.h>
#include <mach/mach.h>
#include <errno.h>
#include <sys/mman.h>
#include <stdbool.h>
static bool enabledForFixture;
static bool inside(void *base, size_t length) { return enabledForFixture && base && length == 84; }
static void *(*ShimRealMmap)(void *, size_t, int, int, int, off_t) = mmap;
#define guest_mmap ShimRealMmap
#define LOG(...) ((void)0)
#define ShimBoundedReservations() enabledForFixture
#include "DeckReservations.inc"
""" + fixture.replace("assert(ShimBoundedReservations() == enabled);", "enabledForFixture = enabled;"))
        subprocess.run(common + ["-Wno-unused-parameter", "-fobjc-arc", "-framework", "Foundation",
                       "spans.m", "-o", "spans"], cwd=source, check=True)
        for mode in ("enabled", "disabled"):
            execute("spans", mode)

        # The standalone default host builds without the optional launcher.
        # Check the actual generated viewport before and after adding it.
        appkit = ["xcrun", "--sdk", "iphoneos", "clang", "-target", "arm64-apple-ios18.0",
                  "-fsyntax-only", "-fobjc-arc", "-Itranslation/AppKit", "-Itranslation/AKSupport",
                  "-Wno-deprecated-declarations", "translation/AppKit/AppKit.m", "translation/AppKit/DeckViews.m"]
        subprocess.run(appkit, cwd=source, check=True)
        prepare.configure_bg3(source)
        io_hid = source / "translation/IOKit"
        subprocess.run(common + ["-dynamiclib", "-fobjc-arc", "-framework", "Foundation",
                       "-framework", "CoreFoundation", "-framework", "IOKit",
                       io_hid / "DeckHID.m", "-o", "hid.dylib"], cwd=source, check=True)
        subprocess.run(common + ["-fobjc-arc", "-framework", "Foundation", "-framework", "CoreFoundation",
                       "-framework", "IOKit", ROOT / "Tests/MacLab/HIDGamepad.m", "-o", "hid-gamepad"],
                       cwd=source, check=True)
        execute("hid-gamepad")
        (source / "reexec-fixture.m").write_text(
            '#import <Foundation/Foundation.h>\n'
            '@interface ReexecFixtureObj : NSObject\n@end\n'
            '@implementation ReexecFixtureObj\n@end\n'
            'int reexec_data_val = 42;\n'
            'static int reexec_bss_val = 0;\n'
            'int reexec_common_val;\n'
            'int *reexec_fixture_data(void) { return &reexec_data_val; }\n'
            'int *reexec_fixture_bss(void) { return &reexec_bss_val; }\n'
            'int *reexec_fixture_common(void) { return &reexec_common_val; }\n'
            'const char *reexec_fixture_objc_class(void) { return NSStringFromClass(ReexecFixtureObj.class).UTF8String; }\n'
        )
        subprocess.run(common + ["-dynamiclib", "-fobjc-arc", "-fcommon", "-framework", "Foundation",
                       "reexec-fixture.m", "-o", "reexec-fixture.dylib"], cwd=source, check=True)
        subprocess.run(common + ["-fobjc-arc", "-framework", "Foundation",
                       ROOT / "Tests/MacLab/SelfReexec.m", "-o", "self-reexec"], cwd=source, check=True)
        execute("self-reexec", str(source / "reexec-fixture.dylib"))
        window_content(source)
        link("-fobjc-arc", "-I.", "-Itranslation/AppKit", "-DTEST_CONTENT_EVENTS=1",
             "-framework", "Foundation", "-framework", "QuartzCore", "-framework", "CoreGraphics",
             ROOT / "Tests/MacLab/WindowContent.m", "-o", "window-events")
        execute("window-events")
        # Use the prepared image and cursor implementations, with no AppKit
        # dependency and no system pointer or screen access on the host.
        cursors = source / "cursor-fixture"
        cursors.mkdir()
        for name in ("Images.h", "Images.m", "DeckCursors.inc"):
            (cursors / name).write_bytes((source / "translation/AppKit" / name).read_bytes())
        for name in ("AKSupport.h", "ImageHints.h"):
            (cursors / name).touch()
        link("-fobjc-arc", "-Icursor-fixture", "-framework", "Foundation", "-framework", "CoreGraphics",
             ROOT / "Tests/MacLab/Cursors.m", "-o", "cursors")
        execute("cursors")

        subprocess.run(appkit, cwd=source, check=True)
        subprocess.run(common + ["-fobjc-arc", "-Itranslation/Metal", "-framework", "Foundation",
                       "-framework", "Metal", "translation/Metal/LibraryContainer.m",
                       str(ROOT / "Tests/MacLab/ShaderFiles.m"), "-Wl,-export_dynamic", "-o", "shaders"],
                       cwd=source, check=True)
        execute("shaders")

        # Only replace the UIKit import. Compile the actual protocol and
        # presenter on macOS and verify scaled pixels using the system GPU.
        inputs = (prepare.LAB / "DeckInput.h").read_text()
        spatial = inputs[inputs.index("@protocol DeckMacSpatialSource"):].split("@end", 1)[0]
        fixture = source / "spatial-fixture"
        fixture.mkdir()
        (fixture / "DeckInput.h").write_text("#import <QuartzCore/QuartzCore.h>\nNS_ASSUME_NONNULL_BEGIN\n" +
                                             spatial + "@end\nNS_ASSUME_NONNULL_END\n")
        link("-fobjc-arc", "-iquote", "spatial-fixture", "-framework", "Foundation",
             "-framework", "QuartzCore", "-framework", "Metal", "-framework", "MetalFX",
             ROOT / "Tests/MacLab/Spatial.m", "-o", "spatial")
        # Also require correct lifetime on queues using unretained references.
        subprocess.run(["./spatial"], cwd=source, check=True, timeout=30,
                       env=dict(os.environ, MTL_DEBUG_LAYER="1", MTL_DEBUG_LAYER_VALIDATE_UNRETAINED_RESOURCES="1"))

        icon_source = (source / "translation/AppKit/DeckCocoa.m").read_text()
        # Exercise the resource path only, independent of named system images
        # and the return type of the enclosing AppKit class method.
        category = icon_source.index("@implementation NSImage (DeckImages)")
        selector = icon_source.index(")imageNamed:(NSString *)name {", category, icon_source.index("@end", category))
        end = icon_source.index("\n}", selector)
        start = icon_source.index("    const char *path = AKGuestBundlePath();", selector, end)
        (source / "IconResource.inc").write_text(icon_source[start:end] + "\n")
        link("-fobjc-arc", "-I.", "-Itranslation/AppKit", "-framework", "AppKit", "-framework", "ImageIO",
             "-lz", ROOT / "Tests/MacLab/IconFamilies.m", "-o", "icons")
        execute("icons")
        subprocess.run(common + ["-fobjc-arc", "-framework", "Foundation", "-framework", "Metal",
                       str(ROOT / "Tests/MacLab/SharedBuffers.m"), "-o", "buffers"], cwd=source, check=True)
        execute("buffers")
        textures = (source / "translation/Metal/BCTextures.m").read_text()
        hooks = textures[textures.index("typedef struct { Class cls; SEL selector; IMP original; } Hook;"):
                         textures.index("static MTLTextureDescriptor *storedDescriptor(")]
        (source / "DepthHooks.inc").write_text(hooks)
        (source / "ReadbackHooks.inc").write_text(hooks[:hooks.index('#include "DeckDepth.inc"')])
        subprocess.run(common + ["-fobjc-arc", "-I.", "-Itranslation/Metal", "-framework", "Foundation",
                       "-framework", "Metal", str(ROOT / "Tests/MacLab/DepthFormats.m"), "-o", "depth"],
                       cwd=source, check=True)
        execute("depth")
        link("-fobjc-arc", "-I.", "-framework", "Foundation", "-framework", "Metal",
             ROOT / "Tests/MacLab/TexelBuffer.m", "-o", "texel-buffer")
        execute("texel-buffer")
        tasks = (source / "translation/AKSupport/Tasks.m").read_text()
        # Include the preparation result without registering any task hooks.
        (source / "Refusal.inc").write_text(tasks[tasks.index("static const char refusedKey;"):
                                                tasks.index("static IMP replace(")])
        subprocess.run(common + ["-fobjc-arc", "-I.", "-framework", "Foundation",
                       str(ROOT / "Tests/MacLab/TaskPipes.m"), "-o", "pipes"], cwd=source, check=True)
        execute("pipes")
        story = (source / "translation/AppKit/Storyboards.m").read_text()
        (source / "TagReader.inc").write_text(story[story.index("@interface AKNibReader"):
                                                   story.index("// AppKit classes whose iOS namesakes")])
        start = story.index('    long long flags = [nib number:@"NSvFlags"')
        (source / "TagRestore.inc").write_text(story[start:story.index("    NSUInteger cell =", start)])
        image = (source / "translation/AppKit/DeckCocoa.m").read_text()
        start = image.index("@interface NSImageView :")
        (source / "ImageControl.inc").write_text(image[start:image.index("@interface NSAnimationContext", start)])
        subprocess.run(common + ["-fobjc-arc", "-I.", "-Itranslation/AppKit", "-framework", "Foundation",
                       "-framework", "CoreGraphics", "translation/AppKit/NibArchive.m",
                       str(ROOT / "Tests/MacLab/WindowViews.m"), "-o", "views"], cwd=source, check=True)
        execute("views")
        # Use the real generated event statements. A worker must observe each
        # show/hide before any subsequent main-thread query can refresh it.
        kit = (source / "translation/AppKit/AppKit.m").read_text().splitlines()

        def statement(prefix):
            line, = [line.strip() for line in kit if line.strip().startswith(prefix)]
            return line

        retire = kit.index("    NSMutableArray *windows=(NSMutableArray *)NSApp.windows;",
                           kit.index("+ (void)ak_retireProcess:(size_t)slot {"))
        hidden = kit.index("        " + statement("window->_uiWindow.hidden=YES;"), retire)
        (source / "VisibilityWindow.inc").write_text("\n".join((
            statement("- (NSUInteger)occlusionState {"),
            "- (void)show { " + statement("[_uiWindow makeKeyAndVisible];") + " }",
            "- (void)order { " + statement("_uiWindow.hidden=NO;") + " }",
            "- (void)hide { " + statement("_uiWindow.hidden = YES;") + " }",
            "+ (void)retire:(size_t)slot {", *kit[retire:hidden + 1], "    }", "}",
        )))
        (source / "VisibilityMain.inc").write_text(statement("- (NSWindow *)mainWindow {") + "\n" +
            "- (instancetype)init { if ((self = [super init])) { _windows = [NSMutableArray new]; " +
            statement("DeckObserveVisibility(self);") + " } return self; }\n")
        subprocess.run(common + ["-fobjc-arc", "-I.", "-Itranslation/AppKit", "-framework", "Foundation",
                       str(ROOT / "Tests/MacLab/WindowVisibility.m"), "-o", "window-visibility"],
                       cwd=source, check=True)
        execute("window-visibility")
        subprocess.run(common + ["-fobjc-arc", "-I.", "-Itranslation/AppKit", "-framework", "Foundation",
                       "-framework", "CoreGraphics", str(ROOT / "Tests/MacLab/DesktopImports.m"),
                       "-o", "desktop-imports"], cwd=source, check=True)
        execute("desktop-imports")
        subprocess.run(common + ["-fobjc-arc", "-Itranslation/AppKit", "-Itranslation/AKSupport",
                       "-framework", "Foundation", "-framework", "CoreGraphics", "-framework", "ImageIO",
                       "translation/AppKit/Images.m", str(ROOT / "Tests/MacLab/Bitmap.m"), "-o", "bitmap"],
                       cwd=source, check=True)
        execute("bitmap")
        cocoa = (source / "translation/AppKit/DeckCocoa.m").read_text()
        # Drive the actual Swift submission, Objective-C bridge and pinned
        # nested run loop. Only the UI, game delegate and process end are fakes.
        protocol = inputs[inputs.index("@protocol DeckWaitingApplication"):].split("@end", 1)[0]
        (source / "Waiting.h").write_text('#import <Foundation/Foundation.h>\n' + protocol + """@end
void WaitingBegin(int);
void WaitingInvalidate(int);
int WaitingRequests(void);
int WaitingEnds(void);
""")
        application = (source / "translation/AppKit/AppKit.m").read_text()
        start = application.index("- (void)terminate:(id)sender {")
        (source / "WaitingTermination.inc").write_text(application[start:application.index("- (void)postEvent:", start)])
        start = cocoa.index("@interface DeckWaitingGame ")
        (source / "WaitingBridge.inc").write_text(cocoa[start:cocoa.index("@implementation NSApplication (DeckModalWindows)", start)])
        launch = application.index("- (void)ak_notify:(NSString *)name sel:(SEL)sel {")
        stop = application.index("- (void)stop:(id)sender {", launch)
        ready = application.index('__attribute__((visibility("hidden"))) BOOL DeckApplicationLoopReady')
        (source / "RunLoopReady.inc").write_text(application[ready:application.index("\n}", ready) + 2])
        (source / "ApplicationRun.inc").write_text(
            application[launch:application.index("- (void)ak_drain {", launch)] + application[stop:application.index("\n", stop)])
        link("-fobjc-arc", "-I.", "-framework", "Foundation", ROOT / "Tests/MacLab/ApplicationRun.m",
             "-o", "application-run")
        execute("application-run")
        launch = (ROOT / "App/Integration/DeckMacLaunch.swift").read_text()
        start = launch.index("    private var canRequestQuit:")
        methods = launch[start:launch.index("    #if DECK_MAC_PREVIEW", start)]
        start = launch.index("    private func submitWaitingQuit()")
        methods += launch[start:launch.index("    private func dismissQuitAlert", start)]
        harness = (ROOT / "Tests/MacLab/WaitingQuit.swift").read_text()
        (source / "Waiting.swift").write_text(harness.replace(
            "    // Insert the actual launch eligibility and submission methods here.", methods))
        link("-fobjc-arc", "-I.", "-c", ROOT / "Tests/MacLab/WaitingQuit.m", "-o", "waiting.o")
        subprocess.run(["xcrun", "--sdk", "macosx", "swiftc", "-parse-as-library", "-swift-version", "6",
                        "-import-objc-header", "Waiting.h", "Waiting.swift", "waiting.o", "-o", "waiting"],
                       cwd=source, check=True)
        for mode in (0, 1, 2, 3, 4, 5):
            subprocess.run(["./waiting", str(mode)], cwd=source, check=True, timeout=6)
        (source / "PlayerMenu.inc").write_text(cocoa[cocoa.index("static BOOL playerMenu("):
                                                     cocoa.index("int DeckApplicationMain(")])
        (source / "Workspace.inc").write_text(cocoa[cocoa.index("@interface NSWorkspaceOpenConfiguration "):
                                                    cocoa.index("@interface NSPasteboard ")])
        subprocess.run(common + ["-fobjc-arc", "-I.", "-framework", "Foundation",
                       str(ROOT / "Tests/MacLab/Workspace.m"), "-o", "workspace"], cwd=source, check=True)
        execute("workspace")
        entry = (prepare.LAB / "DeckRuntime.m").read_text()
        issue = entry.index("void DeckMacRuntimeIssue(int32_t kind, int32_t code) {")
        (source / "RuntimeIssue.inc").write_text(entry[issue:entry.index("\n}", issue) + 2])
        (source / "LaunchIssue.inc").write_text(entry[entry.index("static char missingImport["):
                                                      entry.index("static BOOL hades;")])
        (source / "ObservedException.inc").write_text(entry[entry.index("static bool observingStartup;"):
                                                           entry.index("extern bool DeckMacSeal")])
        (source / "PrepareMetal.inc").write_text(entry[entry.index("static void prepareUnityMetal("):
                                                      entry.index("static int start(")])
        subprocess.run(common + ["-fobjc-arc", "-DTEST_METAL_FACTORY=1", "-dynamiclib", "-framework", "Foundation",
                       str(ROOT / "Tests/MacLab/MetalStartup.m"), "-o", "akMetal.dylib"], cwd=source, check=True)
        viewport = (prepare.LAB / "Adapters/DeckViewport.inc").read_text()
        (source / "DirectTouch.inc").write_text(viewport[:viewport.index("- (void)layoutTouchControlsIn:")])
        mouse = application.index("- (void)mouseConnected:")
        watch = application.index("selector:@selector(lockChanged:)")
        watch = application.index("\n", watch) + 1
        (source / "MouseWatch.inc").write_text(application[watch:application.index("[self addGestureRecognizer:", watch)])
        handlers = application[mouse:application.index("// On the mouse's own queue:", mouse)]
        gate = application.index("- (void)deckMouseAction:")
        fields = application.index("    _Atomic(unsigned) _deckMouseEpoch;")
        (source / "PhysicalMouseState.inc").write_text(
            application[fields:application.index("    __weak UITouch *_deckFinger;", fields)])
        start = application.index("static BOOL AKTouchesAreIndirect(")
        contacts = application[start:application.index("// UIKit's modifiers", start)]
        start = application.index("- (void)touchButton:(unsigned)button pressed:")
        mapped = application[start:application.index("- (void)touchCamera:(BOOL)pressed", start)]
        (source / "PhysicalMouse.inc").write_text(
            handlers + application[gate:application.index("- (void)postMouse:", gate)] + contacts + mapped)
        link("-fobjc-arc", "-I.", "-framework", "Foundation", "-framework", "CoreGraphics",
             ROOT / "Tests/MacLab/PhysicalMouse.m", "-o", "physical-mouse")
        execute("physical-mouse")
        execute("physical-mouse", "main")
        # Run the actual application and view paths together, substituting
        # a counter for the final process exit.
        kit = (source / "translation/AppKit/AppKit.m").read_text()
        start = kit.index("- (void)terminate:(id)sender {")
        (source / "FeedbackTermination.inc").write_text(kit[start:kit.index("- (void)postEvent:", start)])
        start = kit.index("- (BOOL)deckCanRequestQuit {")
        (source / "FeedbackView.inc").write_text(kit[start:kit.index("- (void)layoutTouchControlsIn:", start)])
        views = (source / "ViewLogic.inc").read_text()
        start = views.index("BOOL DeckModalTouch(")
        (source / "FeedbackModal.inc").write_text(views[start:views.index("BOOL DeckHandlePointer(", start)])
        link("-fobjc-arc", "-I.", "-framework", "Foundation", ROOT / "Tests/MacLab/QuitFeedback.m",
             "-o", "quit-feedback")
        execute("quit-feedback")
        link("-fobjc-arc", "-I.", "-framework", "Foundation", ROOT / "Tests/MacLab/GameClient.m",
             ROOT / "Tests/MacLab/ControlABI.cpp", "-lc++", "-o", "game-client")
        for profile in ("dave", "sultan", "control"):
            execute("game-client", profile)
        # With the client compiled in, other SDK providers must still see
        # their own unmodified result and diagnostic buffer.
        link("-fobjc-arc", "-I.", "-DGLADIOS_MAC_GAME_CLIENT=1", "-framework", "Foundation",
             ROOT / "Runtime/MacLab/DeckGameClient.m", ROOT / "Tests/MacLab/SteamStatus.m",
             "-o", "steam-unbound")
        execute("steam-unbound")
        for usb in (0, 1):
            link("-fobjc-arc", f"-DGLADIOS_MAC_STEAM_USB={usb}", "-framework", "Foundation",
                 ROOT / "Tests/MacLab/LocalPlay.m", "-o", "local-play")
            execute("local-play")
        for test in ("DirectTouch", "PlayerStartup", "PowerPort", "ManagedEntry", "ManagedNative", "SteamStatus", "MonoImports", "ModLog", "MonoLibraries", "ManagedHost", "MetalStartup", "Readback", "DesktopSession", "DesktopDevices", "CppOperators", "AudioFrames", "ImageList"):
            subprocess.run(common + ["-fobjc-arc", "-I.", "-framework", "Foundation",
                           str(ROOT / f"Tests/MacLab/{test}.m"), "-o", test], cwd=source, check=True)
            execute(test)
        subprocess.run(["xcrun", "--sdk", "iphoneos", "clang", "-target", "arm64-apple-ios18.0",
                        "-fsyntax-only", "-fobjc-arc", "-Itranslation/AppKit", "-Itranslation/AKSupport",
                        "-Wall", "-Werror", "-Wno-deprecated-declarations", "translation/AppKit/DeckCocoa.m",
                        "translation/AppKit/DeckMacDisplay.m", "translation/AppKit/DeckMacWebView.m",
                        "translation/AppKit/DeckDesktopEvents.m", "translation/AppKit/DeckDisplayLink.m",
                        "translation/AppKit/DeckDesktopGL.m", "translation/AppKit/DeckDesktopOptions.m",
                        "translation/AppKit/DeckDesktopAccessibility.m",
                        "translation/IOKit/DeckHID.m",
                        "translation/AppKit/DeckViews.m", "translation/AppKit/Controls.m"],
                       cwd=source, check=True)
        subprocess.run(common + ["runtime/GuestMemory.c", "runtime/GuestImage.c", "runtime/GuestFixups.c",
                       str(ROOT / "Tests/MacLab/PackedRebases.c"), "-o", "packed"], cwd=source, check=True)
        execute("packed")

        link("-fobjc-arc", "-I.", "-Itranslation/AKSupport", "-framework", "Foundation", "-framework", "Metal",
             "translation/Metal/ManagedStorage.m", ROOT / "Tests/MacLab/HeapSizing.m", "-o", "heap-sizing")
        execute("heap-sizing", "--metal-managed-storage")
        execute("heap-sizing", "--metal-managed-storage", "placement-first")
        link("-fobjc-arc", "-Itranslation/IOKit", "-framework", "Foundation",
             ROOT / "Tests/MacLab/MetalRegistry.m", "-o", "metal-registry")
        execute("metal-registry")
        product_src = folder / "product_src"
        prepare.sources(WORK / "archives", product_src, distribution=True)
        product.configure(product_src)
        native_guest = (product_src / "runtime/NativeGuest.m").read_text()

        # Compile the product's actual retry sites with the pinned resolver.
        def section(start, stop):
            pos = native_guest.index(start)
            return native_guest[pos:native_guest.index(stop, pos)]

        (product_src / "CaseReads.inc").write_text(
            section("static bool case_variant(const char *path,", "static void case_found(") +
            section("static int guest_open(const char *path, int flags, ...) {", "static int guest_stat(const char *path,") +
            section("static int guest_access(const char *path,", "// A guest imports fopen") +
            section("static FILE *traced_fopen(", "static int fopen_flags("))
        (product_src / "ProcessArguments.inc").write_text(
            section("static NSArray<NSString *> *(*original_arguments)(id,SEL);",
                    "static NSBundle *(*original_main_bundle)(id,SEL);"))
        subprocess.run(common + ["-fobjc-arc", "-O2", "-I.", "-framework", "Foundation",
                       str(ROOT / "Tests/MacLab/ProcessArguments.m"), "-o", "process-arguments"],
                       cwd=product_src, check=True)
        subprocess.run(["./process-arguments"], cwd=product_src, check=True, timeout=10)
        subprocess.run(common + ["-I.", "runtime/GuestPaths.c", str(ROOT / "Tests/MacLab/CaseReads.c"),
                       "-o", "case-reads"], cwd=product_src, check=True)
        subprocess.run(["./case-reads"], cwd=product_src, check=True, timeout=10)
        subprocess.run(common + ["-fobjc-arc", "-framework", "Foundation", "runtime/GuestPaths.c",
                       source / "runtime/GuestMemory.c", source / "runtime/GuestImage.c", source / "runtime/GuestLink.c",
                       str(ROOT / "Tests/MacLab/CaseVolume.m"), "-o", "case-volume"], cwd=product_src, check=True)
        subprocess.run(["./case-volume"], cwd=product_src, check=True, timeout=10)
        # Preserve valid in-bundle links and ensure optional absence is
        # handled before either the host path resolver or its symbol hooks.
        opening = native_guest[native_guest.index("static void open_dependencies("):]
        assert (opening.index("if (gl_carried(") < opening.index("DeckOptionalDylib(image, i)")
                < opening.index("handles[i] = ABSENT_LIBRARY;") < opening.index("library_path(original,frameworks)"))
        resolver = native_guest[native_guest.index("static bool resolve(const char *symbol"):]
        assert (resolver.index("DeckAbsentDylib(") < resolver.index("*value = 0;")
                < resolver.index("return weak;") < resolver.index("hook(name)"))
        fallback = '    if (!pointer && !weak && named && host && !absent &&'
        assert resolver.index("DeckDesktopFallback(name)") < resolver.index(fallback) < resolver.index("DeckMacMissingImport(name)")
        (source / "CoherentLookup.inc").write_text(section(fallback, "    if (!pointer && !weak && [native_profile_identifier"))
        link("-fobjc-arc", "-I.", "-Wno-deprecated-declarations", "-framework", "Foundation",
             "-framework", "Security", ROOT / "Tests/MacLab/CoherentSecurity.m", "-o", "coherent-security")
        execute("coherent-security")
        assert "if (!DeckZeroFill(page, &guest.arena, (size_t)(page->address-guest.base), &cleared)) goto done;" in native_guest
        assert "if (!DeckZeroFill(page, &guest.arena, (size_t)(page->address-base+library_offset[k][i])," in native_guest
        # Execute the configured named-library lookup on actual arm64
        # linker output. Inspect the iOS fixture as data only, never dlopen it.
        start = resolver.index("    bool named=binder")
        end = resolver.index("    if (!pointer && !absent) pointer=dlsym(RTLD_DEFAULT,name);", start)
        (source / "NamedHost.inc").write_text(resolver[start:end])
        (source / "vtable.c").write_text('extern const char empty[] __asm__("__objc_empty_vtable");\n'
                                         'const void *fields[] = {(void *)42, empty, (void *)73};\n')
        link("-fobjc-arc", "-I.", "-framework", "Foundation", "runtime/GuestMemory.c", "runtime/GuestImage.c",
             "runtime/GuestFixups.c", ROOT / "Tests/MacLab/ObjCVTable.m", "-o", "vtable")
        for sdk, target, mode in (("macosx", "arm64-apple-macos11.0", "no_fixup_chains"),
                                  ("macosx", "arm64-apple-macos14.0", "fixup_chains"),
                                  ("iphoneos", "arm64-apple-ios18.0", "fixup_chains")):
            subprocess.run(["xcrun", "--sdk", sdk, "clang", "-target", target, "-dynamiclib", "-Wl,-" + mode,
                            "vtable.c", "-lobjc", "-o", "field.dylib"], cwd=source, check=True)
            execute("vtable", mode)
        assert "generic && !DeckZeroFill" not in native_guest
        assert "if (generic) DeckMacRuntimeIssue(3" not in native_guest
        subprocess.run(["xcrun", "--sdk", "iphoneos", "clang", "-target", "arm64-apple-ios18.0",
                        "-fsyntax-only", "-fobjc-arc", "-std=gnu11",
                        "-DTOLKARA_INTEGRATED_AUTH=0", "-DDECK_BG3=0", "-DIDECK_RELEASE=1",
                        "-Iruntime", "-I" + str(prepare.LAB), "-Itranslation/Metal",
                        "runtime/NativeGuest.m"], cwd=product_src, check=True)
        subprocess.run(["xcrun", "--sdk", "iphoneos", "clang++", "-target", "arm64-apple-ios18.0",
                        "-fsyntax-only", "-std=gnu++17", "-Wall", "-Wextra", "-Werror",
                        "-Iruntime", "-I" + str(prepare.LAB),
                        "runtime/GuestOperatorNew.cpp"], cwd=product_src, check=True)
        subprocess.run(["xcrun", "--sdk", "macosx", "clang++", "-arch", "arm64", "-std=gnu++17",
                        "-Wall", "-Wextra", "-Werror", "-O1", "-pthread",
                        "-Iruntime", "-I" + str(prepare.LAB),
                        "runtime/GuestOperatorNew.cpp", str(ROOT / "Tests/MacLab/OperatorNewReexec.cpp"),
                        "-o", "operator-new-reexec"], cwd=product_src, check=True)
        subprocess.run(["./operator-new-reexec"], cwd=product_src, check=True, timeout=15)
        print("PASS: product Mac runtime zero-fills unstaged data pages for all profiles")


if __name__ == "__main__":
    main()
