// SPDX-License-Identifier: GPL-3.0-only
// Windows x64 D3D12 correctness and CPU handoff test. No Steam, textures or shaders.
// Every use of an allocator and every change to an upload waits for the prior fence.
#define COBJMACROS
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <initguid.h>
#include <d3d12.h>
#include <stdint.h>
#include <stdio.h>
#include <stdarg.h>
#include <stdlib.h>
#include <string.h>

enum { SLOTS = 16, WORDS = 64, BLOCKS = 32, N = 80, STRIDE = WORDS * BLOCKS, BYTES = SLOTS * STRIDE * 4 };
typedef ID3D12GraphicsCommandList List;
typedef ID3D12CommandAllocator Alloc;
static ID3D12Device *device;
static ID3D12CommandQueue *queue;
static ID3D12Resource *upload, *readback;
static ID3D12Fence *fence;
static Alloc *allocators[SLOTS];
static List *lists[SLOTS];
static UINT64 serial;
static HANDLE done, output;
static LARGE_INTEGER frequency;
static void report(const char *format, ...) {
    char buffer[480];
    va_list va;
    va_start(va, format);
    int n = vsnprintf(buffer, sizeof(buffer), format, va);
    va_end(va);
    DWORD wrote = 0;
    if (n <= 0 || n >= (int)sizeof(buffer) || !WriteFile(output, buffer, n, &wrote, NULL) ||
        wrote != (DWORD)n)
        ExitProcess(3);
    FlushFileBuffers(output);
}
#define REQUIRE(e)                                                                                           \
    do {                                                                                                     \
        if (!(e)) {                                                                                          \
            report("ERROR check %d\n", __LINE__);                                                            \
            ExitProcess(4);                                                                                  \
        }                                                                                                    \
    } while (0)
#define HR(e)                                                                                                \
    do {                                                                                                     \
        HRESULT hr_ = (e);                                                                                   \
        if (FAILED(hr_)) {                                                                                   \
            report("ERROR hr %d %08lx\n", __LINE__, (unsigned long)hr_);                                     \
            ExitProcess(5);                                                                                  \
        }                                                                                                    \
    } while (0)
static LONGLONG tick(void) {
    LARGE_INTEGER t;
    QueryPerformanceCounter(&t);
    return t.QuadPart;
}
static double ms(LONGLONG x) {
    return 1000.0 * (double)x / frequency.QuadPart;
}
static ID3D12Resource *makeBuffer(D3D12_HEAP_TYPE type, D3D12_RESOURCE_STATES state) {
    D3D12_HEAP_PROPERTIES heap = {.Type = type, .CreationNodeMask = 1, .VisibleNodeMask = 1};
    D3D12_RESOURCE_DESC d = {.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER,
                             .Width = BYTES,
                             .Height = 1,
                             .DepthOrArraySize = 1,
                             .MipLevels = 1,
                             .SampleDesc = {1, 0},
                             .Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR};
    ID3D12Resource *buffer = NULL;
    HR(ID3D12Device_CreateCommittedResource(device, &heap, D3D12_HEAP_FLAG_NONE, &d, state, NULL,
                                            &IID_ID3D12Resource, (void **)&buffer));
    return buffer;
}
static void init(void) {
    D3D12_COMMAND_QUEUE_DESC desc = {.Type = D3D12_COMMAND_LIST_TYPE_DIRECT};
    HR(D3D12CreateDevice(NULL, D3D_FEATURE_LEVEL_11_0, &IID_ID3D12Device, (void **)&device));
    HR(ID3D12Device_CreateCommandQueue(device, &desc, &IID_ID3D12CommandQueue, (void **)&queue));
    HR(ID3D12Device_CreateFence(device, 0, D3D12_FENCE_FLAG_NONE, &IID_ID3D12Fence, (void **)&fence));
    done = CreateEventW(NULL, FALSE, FALSE, NULL);
    REQUIRE(done && QueryPerformanceFrequency(&frequency));
    upload = makeBuffer(D3D12_HEAP_TYPE_UPLOAD, D3D12_RESOURCE_STATE_GENERIC_READ);
    readback = makeBuffer(D3D12_HEAP_TYPE_READBACK, D3D12_RESOURCE_STATE_COPY_DEST);
    for (int i = 0; i < SLOTS; ++i) {
        HR(ID3D12Device_CreateCommandAllocator(device, desc.Type, &IID_ID3D12CommandAllocator,
                                               (void **)&allocators[i]));
        HR(ID3D12Device_CreateCommandList(device, 0, desc.Type, allocators[i], NULL,
                                          &IID_ID3D12GraphicsCommandList, (void **)&lists[i]));
        HR(ID3D12GraphicsCommandList_Close(lists[i]));
    }
}
static void complete(void) {
    ++serial;
    HR(ID3D12CommandQueue_Signal(queue, fence, serial));
    HR(ID3D12Fence_SetEventOnCompletion(fence, serial, done));
    REQUIRE(WaitForSingleObject(done, 15000) == WAIT_OBJECT_0);
    REQUIRE(ID3D12Fence_GetCompletedValue(fence) == serial);
}
static uint32_t stamp(unsigned epoch, unsigned i) {
    return 0x391b6f43u * (epoch + 1u) + i * 193u;
}
static void fill(unsigned epoch) {
    D3D12_RANGE empty = {0, 0};
    uint32_t *p = NULL;
    HR(ID3D12Resource_Map(upload, 0, &empty, (void **)&p));
    for (unsigned i = 0; i < BYTES / sizeof(*p); ++i) p[i] = stamp(epoch, i);
    ID3D12Resource_Unmap(upload, 0, NULL);
}
static unsigned verify(unsigned epoch, unsigned slots) {
    D3D12_RANGE written = {0, 0}, view = {0, slots * STRIDE * sizeof(uint32_t)};
    const uint32_t *p = NULL;
    unsigned wrong = 0;
    HR(ID3D12Resource_Map(readback, 0, &view, (void **)&p));
    for (unsigned i = 0; i < slots * STRIDE; ++i) wrong += p[i] != stamp(epoch, i);
    ID3D12Resource_Unmap(readback, 0, &written);
    return wrong;
}
static void record(List *l, unsigned slot) {
    for (unsigned i = 0; i < BLOCKS; ++i) {
        UINT64 pos = (slot * STRIDE + i * WORDS) * sizeof(uint32_t);
        ID3D12GraphicsCommandList_CopyBufferRegion(l, readback, pos, upload, pos, WORDS * sizeof(uint32_t));
    }
    HR(ID3D12GraphicsCommandList_Close(l));
}
static void submit(List *l) {
    ID3D12CommandList *item = (ID3D12CommandList *)l;
    ID3D12CommandQueue_ExecuteCommandLists(queue, 1, &item);
}
static int compare(const void *a, const void *b) {
    const LONGLONG v = *(const LONGLONG *)a, w = *(const LONGLONG *)b;
    return (v > w) - (v < w);
}
static unsigned batch(int reuse, unsigned base) {
    LONGLONG reset[N], work[N], wait[N], submitSum = 0, resetSum = 0, waitSum = 0, total = 0;
    unsigned errors = 0;
    for (unsigned j = 0; j < N + 8; ++j) {
        unsigned epoch = base + j;
        fill(epoch);
        LONGLONG a = tick(), resets = 0, calls = 0;
        for (unsigned i = 0; i < SLOTS; ++i) HR(ID3D12CommandAllocator_Reset(allocators[i]));
        for (unsigned i = 0; i < SLOTS; ++i) {
            List *l = lists[reuse ? 0 : i];
            LONGLONG b = tick();
            HR(ID3D12GraphicsCommandList_Reset(l, allocators[i], NULL));
            resets += tick() - b;
            record(l, i);
            b = tick();
            submit(l);
            calls += tick() - b;
        }
        LONGLONG b = tick();
        complete();
        LONGLONG e = tick();
        errors += verify(epoch, SLOTS);
        if (j >= 8) {
            reset[j - 8] = resets;
            work[j - 8] = e - a;
            wait[j - 8] = e - b;
            resetSum += resets;
            submitSum += calls;
            waitSum += e - b;
            total += e - a;
        }
    }
    qsort(reset, N, sizeof(*reset), compare);
    qsort(work, N, sizeof(*work), compare);
    qsort(wait, N, sizeof(*wait), compare);
    report("BATCH %d %u %u %.5f %.5f %.5f %.5f %.5f %.5f %.5f\n", reuse, N, errors, ms(resetSum) / N,
           ms(submitSum) / N, ms(waitSum) / N, ms(total) / N, ms(reset[N * 95 / 100 - 1]),
           ms(wait[N * 95 / 100 - 1]), ms(work[N * 95 / 100 - 1]));
    return errors;
}
static unsigned replay(void) {
    // Immutable closed list, exact same command stream. Only the upload contents change.
    unsigned errors = 0;
    HR(ID3D12CommandAllocator_Reset(allocators[0]));
    HR(ID3D12GraphicsCommandList_Reset(lists[0], allocators[0], NULL));
    record(lists[0], 0);
    for (unsigned i = 0; i < 8; ++i) {
        fill(i);
        submit(lists[0]);
        complete();
        unsigned bad = verify(i, 1);
        errors += bad;
        report("REPLAY %u %u\n", i, bad);
    }
    return errors;
}
int WINAPI WinMain(HINSTANCE instance, HINSTANCE old, LPSTR args, int show) {
    (void)instance;
    (void)old;
    (void)args;
    (void)show;
    WCHAR path[32768];
    static const WCHAR suffix[] = L".replay.txt";
    DWORD n = GetModuleFileNameW(NULL, path, 32768);
    if (!n || n > 32768 - sizeof(suffix) / sizeof(*suffix)) return 2;
    memcpy(path + n, suffix, sizeof(suffix));
    output = CreateFileW(path, GENERIC_WRITE, FILE_SHARE_READ, NULL, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, NULL);
    if (output == INVALID_HANDLE_VALUE) return 2;
    report("IDeckReplay 1\n");
    init();
    report("READY\n");
    unsigned errors = replay();
    for (unsigned i = 0; i < 4; ++i) errors += batch(i == 1 || i == 2, 1000 + i * 100);
    for (int i = 0; i < SLOTS; ++i) {
        ID3D12GraphicsCommandList_Release(lists[i]);
        ID3D12CommandAllocator_Release(allocators[i]);
    }
    ID3D12Resource_Release(upload);
    ID3D12Resource_Release(readback);
    ID3D12Fence_Release(fence);
    ID3D12CommandQueue_Release(queue);
    ID3D12Device_Release(device);
    CloseHandle(done);
    report("DONE %u %llu\n", errors, (unsigned long long)serial);
    CloseHandle(output);
    return errors ? 6 : 0;
}
