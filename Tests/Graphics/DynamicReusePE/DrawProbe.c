// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

// Bind one DEFAULT constant buffer to both shader stages, then update it
// between draws without rebinding. Verify the rendered pixels after a delay.
#define COBJMACROS
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <d3d11.h>
#include <d3dcompiler.h>
#include <dxgi.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <wchar.h>
#include <math.h>

#define PIXELS 256u
#define FRAMES 18u
#define DEPTH 3u
#define REQUIRE(x)                                                                                           \
  do {                                                                                                       \
    HRESULT hr_ = (x);                                                                                       \
    if (FAILED(hr_)) {                                                                                       \
      fprintf(out, "error,%d,0x%08lx\n", __LINE__, (unsigned long)hr_);                                      \
      goto cleanup;                                                                                          \
    }                                                                                                        \
  } while (0)
#define DROP(x)                                                                                              \
  do {                                                                                                       \
    if (x) {                                                                                                 \
      IUnknown_Release((IUnknown *)(x));                                                                     \
      (x) = NULL;                                                                                            \
    }                                                                                                        \
  } while (0)

static LRESULT CALLBACK proc(HWND h, UINT m, WPARAM w, LPARAM l) {
  if (m == WM_CLOSE) {
    PostQuitMessage(0);
    return 0;
  }
  return DefWindowProcW(h, m, w, l);
}

static FILE *newReport(void) {
  wchar_t file[MAX_PATH];
  DWORD n = GetModuleFileNameW(NULL, file, MAX_PATH);
  if (!n || n >= MAX_PATH)
    return NULL;
  wchar_t *sep = wcsrchr(file, L'\\');
  if (!sep || (size_t)(sep - file) + 16 >= MAX_PATH)
    return NULL;
  wcscpy(sep + 1, L"result.csv");
  HANDLE empty = CreateFileW(file, GENERIC_WRITE, 0, NULL, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, NULL);
  if (empty == INVALID_HANDLE_VALUE)
    return NULL;
  CloseHandle(empty);
  return _wfopen(file, L"wb");
}

static float word(unsigned seed, unsigned index) { return (float)(seed * 17u + index * 7u + 3u); }

// The vertex stage reads the first and last words. The pixel stage reads
// a second component and a word inside the buffer, with no textures involved.
static const char program[] =
    "cbuffer Test : register(b0) { float4 values[%u]; };\n"
    "struct Varyings { float4 p : SV_POSITION; float2 tag : TEXCOORD0; };\n"
    "Varyings vert(float2 p : POSITION) { Varyings v;"
    "v.p = float4(p, 0.0, 1.0); v.tag = float2(values[0].x, values[%u].w); return v; }\n"
    "float4 frag(Varyings v) : SV_TARGET {"
    "return float4(v.tag, values[0].y, values[%u].z); }\n";

static int checkBuffer(FILE *out, ID3D11Device *dev, ID3D11DeviceContext *ctx, IDXGISwapChain *swap,
                       unsigned bytes, unsigned firstSeed, unsigned *checked, unsigned *errors) {
  int ok = 0;
  ID3DBlob *v = NULL, *p = NULL, *msg = NULL;
  ID3D11Buffer *cb = NULL, *vb = NULL;
  ID3D11VertexShader *vs = NULL;
  ID3D11PixelShader *ps = NULL;
  ID3D11InputLayout *layout = NULL;
  ID3D11RenderTargetView *rt = NULL;
  ID3D11RasterizerState *raster = NULL;
  ID3D11Texture2D *tex = NULL, *reads[DEPTH] = {NULL};
  const unsigned vectors = bytes / 16u, words = bytes / 4u;
  const unsigned indices[4] = {0, words - 1, 1, 4 * (vectors / 2) + 2};
  char source[1024];
  int len = snprintf(source, sizeof source, program, vectors, vectors - 1, vectors / 2);
  if (len <= 0 || (size_t)len >= sizeof source)
    goto cleanup;
  REQUIRE(D3DCompile(source, len, NULL, NULL, NULL, "vert", "vs_4_0", 0, 0, &v, &msg));
  DROP(msg);
  REQUIRE(D3DCompile(source, len, NULL, NULL, NULL, "frag", "ps_4_0", 0, 0, &p, &msg));
  REQUIRE(ID3D11Device_CreateVertexShader(dev, ID3D10Blob_GetBufferPointer(v), ID3D10Blob_GetBufferSize(v),
                                          NULL, &vs));
  REQUIRE(ID3D11Device_CreatePixelShader(dev, ID3D10Blob_GetBufferPointer(p), ID3D10Blob_GetBufferSize(p),
                                         NULL, &ps));
  D3D11_INPUT_ELEMENT_DESC input = {
      "POSITION", 0, DXGI_FORMAT_R32G32_FLOAT, 0, 0, D3D11_INPUT_PER_VERTEX_DATA, 0};
  REQUIRE(ID3D11Device_CreateInputLayout(dev, &input, 1, ID3D10Blob_GetBufferPointer(v),
                                         ID3D10Blob_GetBufferSize(v), &layout));
  const float vertices[] = {-1, -1, -1, 3, 3, -1};
  D3D11_BUFFER_DESC bd = {0};
  bd.ByteWidth = sizeof vertices;
  bd.BindFlags = D3D11_BIND_VERTEX_BUFFER;
  bd.Usage = D3D11_USAGE_IMMUTABLE;
  D3D11_SUBRESOURCE_DATA data = {vertices, 0, 0};
  REQUIRE(ID3D11Device_CreateBuffer(dev, &bd, &data, &vb));
  bd.ByteWidth = bytes;
  bd.BindFlags = D3D11_BIND_CONSTANT_BUFFER;
  bd.Usage = D3D11_USAGE_DEFAULT;
  REQUIRE(ID3D11Device_CreateBuffer(dev, &bd, NULL, &cb));
  D3D11_TEXTURE2D_DESC td = {0};
  td.Width = PIXELS;
  td.Height = td.MipLevels = td.ArraySize = td.SampleDesc.Count = 1;
  td.Format = DXGI_FORMAT_R32G32B32A32_FLOAT;
  td.BindFlags = D3D11_BIND_RENDER_TARGET;
  REQUIRE(ID3D11Device_CreateTexture2D(dev, &td, NULL, &tex));
  REQUIRE(ID3D11Device_CreateRenderTargetView(dev, (ID3D11Resource *)tex, NULL, &rt));
  td.Usage = D3D11_USAGE_STAGING;
  td.BindFlags = 0;
  td.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
  for (unsigned i = 0; i < DEPTH; i++)
    REQUIRE(ID3D11Device_CreateTexture2D(dev, &td, NULL, &reads[i]));
  D3D11_RASTERIZER_DESC rd = {0};
  rd.CullMode = D3D11_CULL_NONE;
  rd.FillMode = D3D11_FILL_SOLID;
  rd.DepthClipEnable = TRUE;
  REQUIRE(ID3D11Device_CreateRasterizerState(dev, &rd, &raster));
  const UINT stride = 2 * sizeof(float), offset = 0;
  ID3D11DeviceContext_IASetInputLayout(ctx, layout);
  ID3D11DeviceContext_IASetPrimitiveTopology(ctx, D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
  ID3D11DeviceContext_IASetVertexBuffers(ctx, 0, 1, &vb, &stride, &offset);
  ID3D11DeviceContext_RSSetState(ctx, raster);
  ID3D11DeviceContext_VSSetShader(ctx, vs, NULL, 0);
  ID3D11DeviceContext_PSSetShader(ctx, ps, NULL, 0);
  ID3D11DeviceContext_VSSetConstantBuffers(ctx, 0, 1, &cb);
  ID3D11DeviceContext_PSSetConstantBuffers(ctx, 0, 1, &cb);
  const unsigned startErrors = *errors;
  for (unsigned f = 0; f < FRAMES + DEPTH; f++) {
    MSG m;
    while (PeekMessageW(&m, NULL, 0, 0, PM_REMOVE)) {
      if (m.message == WM_QUIT)
        goto cleanup;
      TranslateMessage(&m);
      DispatchMessageW(&m);
    }
    ID3D11Resource *dst = (ID3D11Resource *)reads[f % DEPTH];
    if (f >= DEPTH) {
      D3D11_MAPPED_SUBRESOURCE mapped = {0};
      REQUIRE(ID3D11DeviceContext_Map(ctx, dst, 0, D3D11_MAP_READ, 0, &mapped));
      const float *row = (const float *)mapped.pData;
      for (unsigned x = 0; x < PIXELS; x++) {
        unsigned seed = firstSeed + (f - DEPTH) * PIXELS + x;
        for (unsigned channel = 0; channel < 4; channel++) {
          float expected = word(seed, indices[channel]);
          float actual = row[4 * x + channel];
          if (!(fabsf(actual - expected) < 0.49f)) {
            if (*errors < 4)
              fprintf(out, "mismatch,%u,%u,%u,%u,%.5g,%.5g\n", bytes, f - DEPTH, x, channel, (double)expected,
                      (double)actual);
            ++*errors;
          }
          ++*checked;
        }
      }
      ID3D11DeviceContext_Unmap(ctx, dst, 0);
    }
    if (f >= FRAMES)
      continue;
    const FLOAT clear[4] = {0, 0, 0, 0};
    ID3D11DeviceContext_OMSetRenderTargets(ctx, 1, &rt, NULL);
    ID3D11DeviceContext_ClearRenderTargetView(ctx, rt, clear);
    float payload[16384 / sizeof(float)];
    for (unsigned x = 0; x < PIXELS; x++) {
      D3D11_VIEWPORT viewport = {(FLOAT)x, 0, 1, 1, 0, 1};
      ID3D11DeviceContext_RSSetViewports(ctx, 1, &viewport);
      unsigned seed = firstSeed + f * PIXELS + x;
      for (unsigned k = 0; k < words; k++)
        payload[k] = word(seed, k);
      ID3D11DeviceContext_UpdateSubresource(ctx, (ID3D11Resource *)cb, 0, NULL, payload, 0, 0);
      ID3D11DeviceContext_Draw(ctx, 3, 0);
    }
    ID3D11DeviceContext_OMSetRenderTargets(ctx, 0, NULL, NULL);
    ID3D11DeviceContext_CopyResource(ctx, dst, (ID3D11Resource *)tex);
    REQUIRE(IDXGISwapChain_Present(swap, 0, 0));
  }
  ok = 1;
  fprintf(out, "%u,%u,%u,%u\n", bytes, FRAMES * PIXELS, 4 * FRAMES * PIXELS, *errors - startErrors);
  fflush(out);
cleanup:
  ID3D11DeviceContext_ClearState(ctx);
  DROP(msg);
  DROP(v);
  DROP(p);
  DROP(layout);
  DROP(vs);
  DROP(ps);
  DROP(raster);
  DROP(vb);
  DROP(cb);
  DROP(rt);
  DROP(tex);
  for (unsigned i = 0; i < DEPTH; i++)
    DROP(reads[i]);
  return ok;
}

int main(void) {
  FILE *out = newReport();
  if (!out)
    return 2;
  fprintf(out, "bytes,pixels,channels,errors\n");
  fflush(out);
  unsigned checked = 0, errors = 0;
  int result = 3;
  ID3D11Device *dev = NULL;
  ID3D11DeviceContext *ctx = NULL;
  IDXGISwapChain *swap = NULL;
  WNDCLASSW wc = {0};
  wc.lpfnWndProc = proc;
  wc.hInstance = GetModuleHandleW(NULL);
  wc.lpszClassName = L"DXMTDrawProbe";
  RegisterClassW(&wc);
  HWND h = CreateWindowExW(0, wc.lpszClassName, L"DXMT draw check", WS_POPUP | WS_VISIBLE, 0, 0, 960, 540,
                           NULL, NULL, wc.hInstance, NULL);
  if (!h)
    goto cleanup;
  DXGI_SWAP_CHAIN_DESC sw = {0};
  sw.BufferDesc.Width = 960;
  sw.BufferDesc.Height = 540;
  sw.BufferDesc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
  sw.SampleDesc.Count = 1;
  sw.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
  sw.BufferCount = 2;
  sw.OutputWindow = h;
  sw.Windowed = TRUE;
  sw.SwapEffect = DXGI_SWAP_EFFECT_DISCARD;
  D3D_FEATURE_LEVEL level = D3D_FEATURE_LEVEL_11_0, actual;
  REQUIRE(D3D11CreateDeviceAndSwapChain(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, &level, 1, D3D11_SDK_VERSION,
                                        &sw, &swap, &dev, &actual, &ctx));
  const unsigned sizes[] = {4096, 4112, 7168, 8192, 8208, 16384};
  const unsigned n = sizeof sizes / sizeof sizes[0];
  for (unsigned i = 0; i < n; i++)
    if (!checkBuffer(out, dev, ctx, swap, sizes[i], 1 + FRAMES * PIXELS * i, &checked, &errors))
      goto cleanup;
  REQUIRE(ID3D11Device_GetDeviceRemovedReason(dev));
  if (!errors && checked == n * FRAMES * PIXELS * 4u)
    result = 0;
cleanup:
  fprintf(out, "end,%d,%u,%u\n", result, checked, errors);
  fclose(out);
  if (ctx)
    ID3D11DeviceContext_Flush(ctx);
  DROP(ctx);
  DROP(dev);
  DROP(swap);
  if (h)
    DestroyWindow(h);
  return result;
}
