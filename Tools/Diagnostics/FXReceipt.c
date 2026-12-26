// SPDX-License-Identifier: GPL-3.0-only
// Standalone x64 client for GLaDiOS's NGX or XeSS SR adapter. No swapchain.
// Only the sample's own report is written. GLaDiOS records GPU completions separately.
#define COBJMACROS
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <initguid.h>
#include <d3d12.h>
#include <stdint.h>
#include <stddef.h>
#include <stdio.h>
#include <stdarg.h>
#include <string.h>

typedef ID3D12Resource Resource;
typedef ID3D12GraphicsCommandList List;
enum { FRAMES = 8 };
#ifndef IDECK_TEST_XESS
typedef struct Parameters Params;
typedef struct Feature Feature;
typedef uint32_t Result;
typedef Result (*Optimal)(Params *);
enum { SUCCESS_NGX = 1, SUPER_SAMPLING = 1 };
#endif
static HANDLE logFile;
static ID3D12Device *device;
static ID3D12CommandQueue *queue;
static ID3D12CommandAllocator *allocator;
static ID3D12Fence *fence;
static HANDLE completed;
static List *list;
static Resource *color, *depth, *motion, *output, *upload, *readback;
static unsigned iw, ih, ow, oh, inPitch, outPitch;
static UINT64 plane;

static void report(const char *format, ...) {
    char line[512];
    va_list ap;
    va_start(ap, format);
    int n = vsnprintf(line, sizeof line, format, ap);
    va_end(ap);
    DWORD wrote;
    if (n <= 0 || n >= (int)sizeof line || !WriteFile(logFile, line, n, &wrote, NULL) || wrote != (DWORD)n)
        ExitProcess(3);
    FlushFileBuffers(logFile);
}
#define CHECK(expr) do { if (!(expr)) { report("FAIL line=%d %s\n", __LINE__, #expr); ExitProcess(4); } } while (0)
#define HR(expr) do { HRESULT hr_ = (expr); if (FAILED(hr_)) { \
    report("FAIL line=%d hr=%08lx %s\n", __LINE__, (unsigned long)hr_, #expr); ExitProcess(5); } } while (0)
#ifdef IDECK_TEST_XESS
// Independent x64 layout from Intel's public inc/xess/xess{,_d3d12}.h.
// No Intel library or private GLaDiOS structures are linked into this client.
typedef struct { uint32_t x, y; } Size;
typedef struct { uint16_t major, minor, patch, reserved; } Version;
typedef struct {
    Size resolution;
    uint32_t quality, flags, creationMask, visibleMask;
    ID3D12Heap *buffers;
    uint64_t bufferOffset;
    ID3D12Heap *textures;
    uint64_t textureOffset;
    ID3D12PipelineLibrary *library;
} Init;
typedef struct {
    Resource *color, *velocity, *depth, *exposure, *mask, *output;
    float jitterX, jitterY, exposureScale;
    uint32_t reset, width, height;
    Size origins[6];
    ID3D12DescriptorHeap *heap;
    uint32_t heapOffset;
} Execute;
_Static_assert(sizeof(Init) == 64 && sizeof(Execute) == 136 && offsetof(Execute, heapOffset) == 128,
               "XeSS D3D12 requires the x64 ABI");
typedef struct XeSSContext *Context;
static Context context;
enum { ULTRA_QUALITY = 104, INVERTED_DEPTH = 2, AUTO_EXPOSURE = 256 };
#define BRIDGE_NAME "libxess.dll"
#define PREFIX ""
#define XESS(expr) do { int32_t code_ = (expr); report("XeSS %s -> %d\n", #expr, code_); \
    if (code_ != 0) ExitProcess(6); } while (0)
#define FUNCTIONS(X) \
    X(int32_t, xessGetVersion, (Version *)) \
    X(int32_t, xessD3D12CreateContext, (ID3D12Device *, Context *)) \
    X(int32_t, xessGetInputResolution, (Context, const Size *, int, Size *)) \
    X(int32_t, xessD3D12Init, (Context, const Init *)) \
    X(int32_t, xessSetVelocityScale, (Context, float, float)) \
    X(int32_t, xessD3D12Execute, (Context, List *, const Execute *)) \
    X(int32_t, xessDestroyContext, (Context))
#else
#define BRIDGE_NAME "nvngx.dll"
#define PREFIX "NVSDK_NGX_"
#define NGX(expr) do { Result result_ = (expr); report("NGX %s -> %08x\n", #expr, result_); \
    if (result_ != SUCCESS_NGX) ExitProcess(6); } while (0)

// All declarations match Runtime/Graphics/MetalFX/ngx.c. The C exports avoid
// depending on the internal parameter layout or any private rendering entry.
#define FUNCTIONS(X) \
    X(Result, D3D12_Init, (uint64_t, const WCHAR *, void *, ...)) \
    X(Result, D3D12_GetCapabilityParameters, (Params **)) \
    X(Result, D3D12_AllocateParameters, (Params **)) \
    X(Result, D3D12_CreateFeature, (void *, unsigned, const Params *, Feature **)) \
    X(Result, D3D12_EvaluateFeature, (void *, const Feature *, const Params *, void *)) \
    X(Result, D3D12_ReleaseFeature, (Feature *)) \
    X(Result, D3D12_DestroyParameters, (Params *)) \
    X(Result, D3D12_Shutdown, (void)) \
    X(Result, Parameter_GetUI, (const Params *, const char *, uint32_t *)) \
    X(Result, Parameter_GetVoidPointer, (const Params *, const char *, void **)) \
    X(void, Parameter_SetUI, (Params *, const char *, uint32_t)) \
    X(void, Parameter_SetF, (Params *, const char *, float)) \
    X(void, Parameter_SetD3d12Resource, (Params *, const char *, void *))
#endif
#define DECLARE(ret, name, args) static ret (*name) args;
FUNCTIONS(DECLARE)

static HMODULE openBridge(void) {
    // Refuse a non-GLaDiOS D3D12 runtime. Check presence only, never call this symbol.
    const char *providers[] = {"d3d12.dll", "madeira_d3d12.dll"};
    const char *provider = NULL;
    for (unsigned i = 0; i < sizeof providers / sizeof *providers; ++i) {
        HMODULE d3d = GetModuleHandleA(providers[i]);
        if (d3d && GetProcAddress(d3d, "MadeiraD3D12MetalFXV1")) {
            provider = providers[i];
            break;
        }
    }
    CHECK(provider);
    report("RUNTIME %s\n", provider);
    WCHAR path[MAX_PATH];
    static const WCHAR leaf[] = L"\\" BRIDGE_NAME;
    UINT n = GetSystemDirectoryW(path, MAX_PATH);
    CHECK(n && n <= MAX_PATH - sizeof leaf / sizeof *leaf);
    memcpy(path + n, leaf, sizeof leaf);
    HMODULE dll = LoadLibraryW(path);
    if (!dll) {
        report("FAIL system " BRIDGE_NAME " error=%lu\n", GetLastError());
        ExitProcess(7);
    }
#define LOAD(ret, name, args) name = (ret (*) args)(uintptr_t)GetProcAddress(dll, PREFIX #name); CHECK(name);
    FUNCTIONS(LOAD)
    return dll;
}

static void query(void) {
#ifdef IDECK_TEST_XESS
    Version version = {0};
    Size target = {ow, oh}, input = {0};
    XESS(xessGetVersion(&version));
    report("VERSION %u.%u.%u\n", version.major, version.minor, version.patch);
    XESS(xessD3D12CreateContext(device, &context));
    CHECK(context);
    XESS(xessGetInputResolution(context, &target, ULTRA_QUALITY, &input));
    iw = input.x;
    ih = input.y;
    report("PLAN input=%ux%u output=%ux%u quality=%d\n", iw, ih, ow, oh, ULTRA_QUALITY);
#else
    Params *caps = NULL;
    uint32_t available = 0;
    void *optimal = NULL;
    NGX(D3D12_Init(1, L".", device, 1u));
    NGX(D3D12_GetCapabilityParameters(&caps));
    NGX(Parameter_GetUI(caps, "SuperSampling.Available", &available));
    CHECK(available == 1);
    NGX(Parameter_GetVoidPointer(caps, "DLSSOptimalSettingsCallback", &optimal));
    CHECK(optimal);
    Parameter_SetUI(caps, "Width", ow);
    Parameter_SetUI(caps, "Height", oh);
    NGX(((Optimal)optimal)(caps));
    NGX(Parameter_GetUI(caps, "OutWidth", &iw));
    NGX(Parameter_GetUI(caps, "OutHeight", &ih));
    NGX(D3D12_DestroyParameters(caps));
    report("PLAN input=%ux%u output=%ux%u available=%u\n", iw, ih, ow, oh, available);
#endif
    CHECK(iw >= 256 && ih >= 160 && iw < ow && ih < oh && iw * 2 >= ow && ih * 2 >= oh);
}

static Resource *resource(D3D12_HEAP_TYPE type, D3D12_RESOURCE_DESC desc, D3D12_RESOURCE_STATES state) {
    D3D12_HEAP_PROPERTIES heap = {.Type = type, .CreationNodeMask = 1, .VisibleNodeMask = 1};
    Resource *res = NULL;
    desc.DepthOrArraySize = desc.MipLevels = desc.SampleDesc.Count = 1;
    HR(ID3D12Device_CreateCommittedResource(device, &heap, D3D12_HEAP_FLAG_NONE, &desc,
                                           state, NULL, &IID_ID3D12Resource, (void **)&res));
    return res;
}

static void prepare(void) {
    D3D12_COMMAND_QUEUE_DESC desc = {.Type = D3D12_COMMAND_LIST_TYPE_DIRECT};
    HR(ID3D12Device_CreateCommandQueue(device, &desc, &IID_ID3D12CommandQueue, (void **)&queue));
    HR(ID3D12Device_CreateCommandAllocator(device, desc.Type, &IID_ID3D12CommandAllocator, (void **)&allocator));
    HR(ID3D12Device_CreateCommandList(device, 0, desc.Type, allocator, NULL,
                                     &IID_ID3D12GraphicsCommandList, (void **)&list));
    HR(ID3D12Device_CreateFence(device, 0, D3D12_FENCE_FLAG_NONE, &IID_ID3D12Fence, (void **)&fence));
    completed = CreateEventW(NULL, FALSE, FALSE, NULL);
    CHECK(completed);

    D3D12_RESOURCE_DESC tex = {.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE2D, .Width = iw, .Height = ih,
                               .Format = DXGI_FORMAT_R8G8B8A8_UNORM};
    color = resource(D3D12_HEAP_TYPE_DEFAULT, tex, D3D12_RESOURCE_STATE_COPY_DEST);
    tex.Format = DXGI_FORMAT_R32_FLOAT;
    depth = resource(D3D12_HEAP_TYPE_DEFAULT, tex, D3D12_RESOURCE_STATE_COPY_DEST);
    tex.Format = DXGI_FORMAT_R16G16_FLOAT;
    motion = resource(D3D12_HEAP_TYPE_DEFAULT, tex, D3D12_RESOURCE_STATE_COPY_DEST);
    tex.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    tex.Width = ow;
    tex.Height = oh;
    tex.Flags = D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS | D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET;
    output = resource(D3D12_HEAP_TYPE_DEFAULT, tex, D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
    // Each format has four bytes per texel. Align rows to 256 and planes to 512.
    inPitch = (iw * 4 + 255) & ~255u;
    outPitch = (ow * 4 + 255) & ~255u;
    plane = ((UINT64)ih * inPitch + 511) & ~511ull;
    D3D12_RESOURCE_DESC buf = {.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER, .Width = plane * 3,
                               .Height = 1, .Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR};
    upload = resource(D3D12_HEAP_TYPE_UPLOAD, buf, D3D12_RESOURCE_STATE_GENERIC_READ);
    buf.Width = (UINT64)outPitch * oh;
    readback = resource(D3D12_HEAP_TYPE_READBACK, buf, D3D12_RESOURCE_STATE_COPY_DEST);
}

static void transition(Resource *res, D3D12_RESOURCE_STATES before, D3D12_RESOURCE_STATES after) {
    D3D12_RESOURCE_BARRIER b = {.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION,
                                .Transition = {res, 0, before, after}};
    ID3D12GraphicsCommandList_ResourceBarrier(list, 1, &b);
}

static void transfer(Resource *tex, DXGI_FORMAT format, unsigned index, int download) {
    D3D12_TEXTURE_COPY_LOCATION t = {.pResource = tex, .Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX};
    D3D12_TEXTURE_COPY_LOCATION b = {
        .pResource = download ? readback : upload,
        .Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT,
        .PlacedFootprint = {plane * index, {format, download ? ow : iw, download ? oh : ih, 1,
                                           download ? outPitch : inPitch}}};
    if (download) ID3D12GraphicsCommandList_CopyTextureRegion(list, &b, 0, 0, 0, &t, NULL);
    else ID3D12GraphicsCommandList_CopyTextureRegion(list, &t, 0, 0, 0, &b, NULL);
}

// A green foreground rectangle moves across a red/blue background. The
// second shot reverses both the background and motion, with a history reset.
static unsigned center(unsigned frame) {
    unsigned phase = frame < 4 ? frame : 7 - frame;
    return iw / 2 - 3 * (iw / 32) + 2 * phase * (iw / 32);
}
static void fill(unsigned frame) {
    D3D12_RANGE empty = {0, 0};
    uint8_t *base;
    HR(ID3D12Resource_Map(upload, 0, &empty, (void **)&base));
    unsigned cx = center(frame);
    // Half-precision X = -1 or +1, Y = 0. MV.Scale.X converts to pixels.
    uint32_t mv = frame % 4 == 0 ? 0 : frame < 4 ? 0xbc00u : 0x3c00u;
    for (unsigned y = 0; y < ih; ++y) {
        uint32_t *row = (uint32_t *)(base + y * inPitch);
        uint32_t *z = (uint32_t *)(base + plane + y * inPitch);
        uint32_t *v = (uint32_t *)(base + 2 * plane + y * inPitch);
        for (unsigned x = 0; x < iw; ++x) {
            int box = x >= cx - iw / 10 && x < cx + iw / 10 && y >= ih / 3 && y < ih * 2 / 3;
            int red = (x < iw / 2) != (frame >= 4);
            row[x] = box ? 0xff20e020u : red ? 0xff2020e0u : 0xffe02020u;
            z[x] = box ? 0x3f400000u : 0x3e800000u; // reversed depth, 0.75 and 0.25
            v[x] = box ? mv : 0;
        }
    }
    ID3D12Resource_Unmap(upload, 0, NULL);
}

static void submit(unsigned frame) {
    HR(ID3D12GraphicsCommandList_Close(list));
    ID3D12CommandList *item = (ID3D12CommandList *)list;
    ID3D12CommandQueue_ExecuteCommandLists(queue, 1, &item);
    UINT64 serial = frame + 1;
    HR(ID3D12CommandQueue_Signal(queue, fence, serial));
    HR(ID3D12Fence_SetEventOnCompletion(fence, serial, completed));
    CHECK(WaitForSingleObject(completed, 15000) == WAIT_OBJECT_0);
    CHECK(ID3D12Fence_GetCompletedValue(fence) == serial);
}

static unsigned inspect(unsigned frame) {
    D3D12_RANGE view = {0, (SIZE_T)outPitch * oh}, empty = {0, 0};
    uint8_t *base;
    HR(ID3D12Resource_Map(readback, 0, &view, (void **)&base));
    unsigned bad = 0, tested = 0, green = 0, sum = 0;
    // Ignore boundaries where a temporal filter naturally mixes the regions.
    for (unsigned j = 1; j < 32; ++j) {
        const uint8_t *row = base + (oh * j / 32) * outPitch;
        for (unsigned i = 1; i < 64; ++i) {
            const uint8_t *p = row + (ow * i / 64) * 4;
            int r = p[0], g = p[1], b = p[2];
            if (g > r + 48 && g > b + 48) { ++green; sum += i; }
            if (i > 14 && i < 50) continue;
            int red = (i < 32) != (frame >= 4);
            bad += (red ? r - b : b - r) < 64;
            ++tested;
        }
    }
    ID3D12Resource_Unmap(readback, 0, &empty);
    double expected = (double)center(frame) / iw;
    double actual = green ? (double)sum / (64 * green) : 0;
    report("FRAME %u fence=%u reset=%d backgroundErrors=%u/%u green=%u center=%.4f expected=%.4f\n",
           frame, frame + 1, frame % 4 == 0, bad, tested, green, actual, expected);
    return bad * 100 > tested || green < 70 || green > 210 ||
           actual < expected - 0.04 || actual > expected + 0.04;
}

static unsigned frames(void) {
#ifndef IDECK_TEST_XESS
    Params *p = NULL;
    Feature *feature = NULL;
#endif
    unsigned errors = 0;
    prepare();
#ifdef IDECK_TEST_XESS
    Init settings = {.resolution = {ow, oh}, .quality = ULTRA_QUALITY, .flags = INVERTED_DEPTH | AUTO_EXPOSURE};
    XESS(xessD3D12Init(context, &settings));
    XESS(xessSetVelocityScale(context, (float)(2 * (iw / 32)), 1.f));
#else
    NGX(D3D12_AllocateParameters(&p));
    Parameter_SetUI(p, "Width", iw);
    Parameter_SetUI(p, "Height", ih);
    Parameter_SetUI(p, "OutWidth", ow);
    Parameter_SetUI(p, "OutHeight", oh);
    Parameter_SetUI(p, "DLSS.Feature.Create.Flags", 2 | 8 | 64); // low-res MV, reversed depth, auto-exposure
    NGX(D3D12_CreateFeature(list, SUPER_SAMPLING, p, &feature));
    CHECK(feature);
    Parameter_SetD3d12Resource(p, "Color", color);
    Parameter_SetD3d12Resource(p, "Depth", depth);
    Parameter_SetD3d12Resource(p, "MotionVectors", motion);
    Parameter_SetD3d12Resource(p, "Output", output);
    Parameter_SetF(p, "MV.Scale.X", (float)(2 * (iw / 32)));
    Parameter_SetF(p, "MV.Scale.Y", 1);
    Parameter_SetF(p, "DLSS.Pre.Exposure", 1);
#endif
    for (unsigned i = 0; i < FRAMES; ++i) {
        if (i) {
            HR(ID3D12CommandAllocator_Reset(allocator));
            HR(ID3D12GraphicsCommandList_Reset(list, allocator, NULL));
        }
        fill(i);
        transfer(color, DXGI_FORMAT_R8G8B8A8_UNORM, 0, 0);
        transfer(depth, DXGI_FORMAT_R32_FLOAT, 1, 0);
        transfer(motion, DXGI_FORMAT_R16G16_FLOAT, 2, 0);
        const D3D12_RESOURCE_STATES src = D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE;
        transition(color, D3D12_RESOURCE_STATE_COPY_DEST, src);
        transition(depth, D3D12_RESOURCE_STATE_COPY_DEST, src);
        transition(motion, D3D12_RESOURCE_STATE_COPY_DEST, src);
#ifdef IDECK_TEST_XESS
        Execute args = {.color = color, .velocity = motion, .depth = depth, .output = output,
                        .jitterX = (i & 1) ? 0.25f : -0.25f, .jitterY = (i & 1) ? -0.25f : 0.25f,
                        .exposureScale = 1, .reset = i % 4 == 0, .width = iw, .height = ih};
        XESS(xessD3D12Execute(context, list, &args));
#else
        Parameter_SetF(p, "Jitter.Offset.X", (i & 1) ? 0.25f : -0.25f);
        Parameter_SetF(p, "Jitter.Offset.Y", (i & 1) ? -0.25f : 0.25f);
        Parameter_SetUI(p, "Reset", i % 4 == 0);
        NGX(D3D12_EvaluateFeature(list, feature, p, NULL));
#endif
        transition(output, D3D12_RESOURCE_STATE_UNORDERED_ACCESS, D3D12_RESOURCE_STATE_COPY_SOURCE);
        transfer(output, DXGI_FORMAT_R8G8B8A8_UNORM, 0, 1);
        transition(output, D3D12_RESOURCE_STATE_COPY_SOURCE, D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
        transition(color, src, D3D12_RESOURCE_STATE_COPY_DEST);
        transition(depth, src, D3D12_RESOURCE_STATE_COPY_DEST);
        transition(motion, src, D3D12_RESOURCE_STATE_COPY_DEST);
        submit(i);
        errors += inspect(i);
    }
#ifndef IDECK_TEST_XESS
    NGX(D3D12_ReleaseFeature(feature));
    NGX(D3D12_DestroyParameters(p));
#endif
    ID3D12GraphicsCommandList_Release(list);
    ID3D12CommandAllocator_Release(allocator);
    Resource *used[] = {color, depth, motion, output, upload, readback};
    for (unsigned i = 0; i < sizeof used / sizeof *used; ++i) ID3D12Resource_Release(used[i]);
    ID3D12Fence_Release(fence);
    ID3D12CommandQueue_Release(queue);
    CloseHandle(completed);
    return errors;
}

int WINAPI WinMain(HINSTANCE instance, HINSTANCE previous, LPSTR args, int show) {
    (void)instance; (void)previous; (void)show;
    WCHAR path[32768];
    static const WCHAR suffix[] = L".fx.txt";
    DWORD n = GetModuleFileNameW(NULL, path, 32768);
    if (!n || n > 32768 - sizeof suffix / sizeof *suffix) return 2;
    memcpy(path + n, suffix, sizeof suffix);
    logFile = CreateFileW(path, GENERIC_WRITE, FILE_SHARE_READ, NULL, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, NULL);
    if (logFile == INVALID_HANDLE_VALUE) return 2;
    int queryOnly = !strcmp(args, "--query-only");
    ow = GetSystemMetrics(SM_CXSCREEN);
    oh = GetSystemMetrics(SM_CYSCREEN);
    report("FXReceipt 1 screen=%ux%u queryOnly=%d\n", ow, oh, queryOnly);
    if (*args && !queryOnly) {
        char extra;
        CHECK(sscanf(args, "%4ux%4u %c", &ow, &oh, &extra) == 2);
    }
    CHECK(ow >= 512 && oh >= 320 && ow <= 4096 && oh <= 3072);
    HR(D3D12CreateDevice(NULL, D3D_FEATURE_LEVEL_11_0, &IID_ID3D12Device, (void **)&device));
    report("DEVICE ready\n");
    HMODULE dll = openBridge();
    query();
    unsigned errors = queryOnly ? 0 : frames();
#ifdef IDECK_TEST_XESS
    XESS(xessDestroyContext(context));
#else
    NGX(D3D12_Shutdown());
#endif
    FreeLibrary(dll);
    ID3D12Device_Release(device);
    if (!queryOnly) Sleep(1000); // The host writes its independent receipt asynchronously.
    if (queryOnly) report("DONE query-only\n");
    else report("DONE frames=%u errors=%u\n", FRAMES, errors);
    CloseHandle(logFile);
    return errors ? 8 : 0;
}
