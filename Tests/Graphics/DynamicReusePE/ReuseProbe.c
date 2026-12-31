// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

// Standalone local D3D11 workload. No game data, hooks or shaders are used.
// All writes update a DEFAULT buffer in full. DYNAMIC maps take another path.
#define COBJMACROS
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <d3d11.h>
#include <dxgi.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <wchar.h>
#define BYTES 7168u
#define WORDS (BYTES / 4u)
#define CHECKS 8u
#define CAP 4u
#define VERIFY(x)                                                                                            \
  do {                                                                                                       \
    hr = (x);                                                                                                \
    if (FAILED(hr)) {                                                                                        \
      fprintf(out, "error,%d,0x%08lx\n", __LINE__, (unsigned long)hr);                                       \
      goto done;                                                                                             \
    }                                                                                                        \
  } while (0)
#define DROP(x)                                                                                              \
  do {                                                                                                       \
    if (x) {                                                                                                 \
      IUnknown_Release((IUnknown *)(x));                                                                     \
      (x) = NULL;                                                                                            \
    }                                                                                                        \
  } while (0)
typedef struct VerifyCell {
  ID3D11Buffer *stage;
  unsigned value;
} VerifyCell;
static uint32_t pattern(unsigned seed, unsigned i) { return seed * 65537u + i * 1009u + (i >> 1); }
static LRESULT CALLBACK proc(HWND h, UINT m, WPARAM w, LPARAM l) {
  if (m == WM_CLOSE) {
    PostQuitMessage(0);
    return 0;
  }
  return DefWindowProcW(h, m, w, l);
}
static LONGLONG now(void) {
  LARGE_INTEGER t;
  QueryPerformanceCounter(&t);
  return t.QuadPart;
}
static LONGLONG cpu(void) {
  FILETIME c, e, k, u;
  if (!GetThreadTimes(GetCurrentThread(), &c, &e, &k, &u))
    return 0;
  return ((LONGLONG)(k.dwHighDateTime + u.dwHighDateTime) << 32) + k.dwLowDateTime + u.dwLowDateTime;
}
int main(void) {
  wchar_t file[MAX_PATH];
  DWORD n = GetModuleFileNameW(NULL, file, MAX_PATH);
  if (n < 5 || n >= MAX_PATH || !wcsrchr(file, L'\\'))
    return 1;
  size_t len = (size_t)(wcsrchr(file, L'\\') - file) + 1;
  if (len + 16 >= MAX_PATH)
    return 1;
  wcscpy(file + len, L"result.csv");
  HANDLE check = CreateFileW(file, GENERIC_WRITE, 0, NULL, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, NULL);
  if (check == INVALID_HANDLE_VALUE)
    return 2;
  CloseHandle(check);
  FILE *out = _wfopen(file, L"wb");
  if (!out)
    return 3;
  HRESULT hr = S_OK;
  int result = 4;
  ID3D11Device *dev = NULL;
  ID3D11DeviceContext *ctx = NULL;
  IDXGISwapChain *swap = NULL;
  ID3D11Buffer *src = NULL;
  ID3D11Texture2D *back = NULL;
  ID3D11RenderTargetView *rtv = NULL;
  ID3D11DeviceContext *deferred = NULL;
  ID3D11CommandList *commands = NULL;
  ID3D11Buffer *replay = NULL;
  unsigned replay_checks = 0;
  VerifyCell ring[CAP][CHECKS] = {0};
  unsigned checks = 0, seed = 1, errors = 0;
  WNDCLASSW wc = {0};
  wc.lpfnWndProc = proc;
  wc.hInstance = GetModuleHandleW(NULL);
  wc.lpszClassName = L"DXMTReuseProbe";
  RegisterClassW(&wc);
  HWND hwnd = CreateWindowExW(0, wc.lpszClassName, L"DXMT Reuse Probe", WS_POPUP | WS_VISIBLE, 0, 0, 960, 540,
                              NULL, NULL, wc.hInstance, NULL);
  if (!hwnd)
    goto done;
  DXGI_SWAP_CHAIN_DESC sw = {0};
  sw.BufferDesc.Width = 960;
  sw.BufferDesc.Height = 540;
  sw.BufferDesc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
  sw.SampleDesc.Count = 1;
  sw.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
  sw.BufferCount = 2;
  sw.OutputWindow = hwnd;
  sw.Windowed = TRUE;
  sw.SwapEffect = DXGI_SWAP_EFFECT_DISCARD;
  D3D_FEATURE_LEVEL level = D3D_FEATURE_LEVEL_11_0, achieved;
  VERIFY(D3D11CreateDeviceAndSwapChain(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, &level, 1, D3D11_SDK_VERSION,
                                       &sw, &swap, &dev, &achieved, &ctx));
  VERIFY(IDXGISwapChain_GetBuffer(swap, 0, &IID_ID3D11Texture2D, (void **)&back));
  VERIFY(ID3D11Device_CreateRenderTargetView(dev, (ID3D11Resource *)back, NULL, &rtv));
  D3D11_BUFFER_DESC b = {0};
  b.ByteWidth = BYTES;
  b.BindFlags = D3D11_BIND_CONSTANT_BUFFER;
  b.Usage = D3D11_USAGE_DEFAULT;
  VERIFY(ID3D11Device_CreateBuffer(dev, &b, NULL, &src));
  b.BindFlags = 0;
  b.Usage = D3D11_USAGE_STAGING;
  b.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
  for (unsigned i = 0; i < CAP; i++)
    for (unsigned j = 0; j < CHECKS; j++)
      VERIFY(ID3D11Device_CreateBuffer(dev, &b, NULL, &ring[i][j].stage));
  LARGE_INTEGER freq;
  QueryPerformanceFrequency(&freq);
  fprintf(out, "burst,depth,frame,submits,wall_us,thread_us,wait_us,readbacks,errors\n");
  const unsigned loads[] = {64, 590, 1180, 2360, 4096};
  uint32_t data[WORDS] = {0};
  for (unsigned g = 0; g < sizeof(loads) / sizeof(loads[0]); g++) {
    for (unsigned depth = 1; depth <= 3; depth += 2) {
      for (unsigned frame = 0; frame < 128 + depth; frame++) {
        MSG msg;
        while (PeekMessageW(&msg, NULL, 0, 0, PM_REMOVE)) {
          if (msg.message == WM_QUIT)
            goto done;
          TranslateMessage(&msg);
          DispatchMessageW(&msg);
        }
        unsigned burst = loads[g];
        VerifyCell *cells = ring[frame % depth];
        LONGLONG before = now();
        if (frame >= depth) {
          for (unsigned v = 0; v < CHECKS; v++) {
            D3D11_MAPPED_SUBRESOURCE mapped;
            VERIFY(ID3D11DeviceContext_Map(ctx, (ID3D11Resource *)cells[v].stage, 0, D3D11_MAP_READ, 0,
                                           &mapped));
            const uint32_t *actual = (const uint32_t *)mapped.pData;
            for (unsigned k = 0; k < WORDS; k++)
              if (actual[k] != pattern(cells[v].value, k)) {
                errors++;
                break;
              }
            ID3D11DeviceContext_Unmap(ctx, (ID3D11Resource *)cells[v].stage, 0);
            checks++;
          }
        }
        if (frame >= 128)
          continue;
        FLOAT rgba[4] = {0.018f, (g + 1) * .08f, .13f + (frame / 128.f) * .28f, 1.f};
        ID3D11DeviceContext_ClearRenderTargetView(ctx, rtv, rgba);
        LONGLONG baseCpu = cpu(), base = now();
        unsigned v = 0;
        for (unsigned k = 0; k < burst; k++, seed++) {
          // Fill every byte. This deliberately includes a fixed amount of CPU work.
          for (unsigned j = 0; j < WORDS; j++)
            data[j] = pattern(seed, j);
          ID3D11DeviceContext_UpdateSubresource(ctx, (ID3D11Resource *)src, 0, NULL, data, 0, 0);
          if (v < CHECKS && k == (burst - 1) * v / (CHECKS - 1)) {
            ID3D11DeviceContext_CopyResource(ctx, (ID3D11Resource *)cells[v].stage, (ID3D11Resource *)src);
            cells[v++].value = seed;
          }
        }
        LONGLONG finish = now(), endCpu = cpu();
        if (v != CHECKS)
          goto done;
        VERIFY(IDXGISwapChain_Present(swap, 0, 0));
        fprintf(out, "%u,%u,%u,%u,%.3f,%.3f,%.3f,%u,%u\n", burst, depth, frame, v,
                (finish - base) * 1e6 / freq.QuadPart, (endCpu - baseCpu) * .1,
                (base - before) * 1e6 / freq.QuadPart, checks, errors);
        if (!(frame % 16))
          fflush(out);
      }
    }
  }
  fflush(out);
  // A recorded list can execute repeatedly while earlier work is outstanding.
  // Check the last constant from the list and the subsequent immediate update
  // before and after each replay. A reused tail slice would corrupt the latter.
  b.BindFlags = D3D11_BIND_CONSTANT_BUFFER;
  b.Usage = D3D11_USAGE_DEFAULT;
  b.CPUAccessFlags = 0;
  VERIFY(ID3D11Device_CreateBuffer(dev, &b, NULL, &replay));
  VERIFY(ID3D11Device_CreateDeferredContext(dev, 0, &deferred));
  for (unsigned n = 0; n < 98; n++, seed++) {
    for (unsigned j = 0; j < WORDS; j++)
      data[j] = pattern(seed, j);
    ID3D11DeviceContext_UpdateSubresource(deferred, (ID3D11Resource *)replay, 0, NULL, data, 0, 0);
  }
  const unsigned recorded = seed - 1;
  VERIFY(ID3D11DeviceContext_FinishCommandList(deferred, FALSE, &commands));
  for (unsigned pass = 0; pass < 8; pass++) {
    for (unsigned r = 0; r < CHECKS; r += 2, seed++) {
      VerifyCell *cells = ring[0];
      ID3D11DeviceContext_ExecuteCommandList(ctx, commands, TRUE);
      ID3D11DeviceContext_CopyResource(ctx, (ID3D11Resource *)cells[r].stage, (ID3D11Resource *)replay);
      cells[r].value = recorded;
      for (unsigned j = 0; j < WORDS; j++)
        data[j] = pattern(seed, j);
      ID3D11DeviceContext_UpdateSubresource(ctx, (ID3D11Resource *)replay, 0, NULL, data, 0, 0);
      ID3D11DeviceContext_CopyResource(ctx, (ID3D11Resource *)cells[r + 1].stage, (ID3D11Resource *)replay);
      cells[r + 1].value = seed;
    }
    for (unsigned r = 0; r < CHECKS; r++) {
      D3D11_MAPPED_SUBRESOURCE mapped;
      VERIFY(ID3D11DeviceContext_Map(ctx, (ID3D11Resource *)ring[0][r].stage, 0, D3D11_MAP_READ, 0, &mapped));
      const uint32_t *actual = (const uint32_t *)mapped.pData;
      for (unsigned j = 0; j < WORDS; j++)
        if (actual[j] != pattern(ring[0][r].value, j)) {
          errors++;
          break;
        }
      ID3D11DeviceContext_Unmap(ctx, (ID3D11Resource *)ring[0][r].stage, 0);
      replay_checks++;
    }
  }
  fprintf(out, "deferred,%u,%u\n", replay_checks, errors);
  VERIFY(ID3D11Device_GetDeviceRemovedReason(dev));
  if (checks == 10240 && replay_checks == 64 && !errors)
    result = 0;
done:
  fprintf(out, "end,%d,%u,%u\n", result, checks, errors);
  fclose(out);
  if (ctx) {
    ID3D11DeviceContext_ClearState(ctx);
    ID3D11DeviceContext_Flush(ctx);
  }
  for (unsigned i = 0; i < CAP; i++)
    for (unsigned j = 0; j < CHECKS; j++)
      DROP(ring[i][j].stage);
  DROP(commands);
  DROP(deferred);
  DROP(replay);
  DROP(src);
  DROP(rtv);
  DROP(back);
  DROP(swap);
  DROP(ctx);
  DROP(dev);
  if (hwnd)
    DestroyWindow(hwnd);
  return result;
}
