// SPDX-License-Identifier: GPL-3.0-only
// A standalone CPU workload for GLaDiOS. It needs neither a game nor a graphics API.
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <io.h>
#include <fcntl.h>
#else
#include <time.h>
#endif

enum { Groups = 32, Tiles = 16, Visible = 10, Objects = 24, Rounds = 256, Phases = 6 };
typedef uint32_t Pack __attribute__((vector_size(16)));
typedef struct {
    Pack pos, scale;
    uint32_t mask, key, min, bias;
} Object;
typedef uint32_t (*Kernel)(const Object *, uint32_t);
static Object scene[Groups][Tiles][Objects];
static uint32_t values[Groups][Phases];
static uint64_t elapsed[Groups][Phases];
static const char *const labels[Phases] = {"first", "repeat", "turn", "repeat_turn", "return", "repeat_return"};

static uint64_t now(void) {
#ifdef _WIN32
    LARGE_INTEGER t;
    if (!QueryPerformanceCounter(&t)) exit(2);
    return (uint64_t)t.QuadPart;
#else
    struct timespec t;
    if (clock_gettime(CLOCK_MONOTONIC, &t)) exit(2);
    return (uint64_t)t.tv_sec * 1000000000u + (uint64_t)t.tv_nsec;
#endif
}

// The calls have distinct static entry points. The probe does not allocate executable memory.
static inline __attribute__((always_inline)) uint32_t tile(const Object *o, uint32_t view, uint32_t id) {
    Pack sum = {id, id + 6, id + 12, id + 18};
    uint32_t distance = id;
#pragma clang loop unroll(full)
    for (unsigned j = 0; j < Objects; ++j) {
        if (!(o[j].mask & view)) continue;
        Pack shifted = o[j].pos + o[j].scale * (uint32_t)(id + j + 1);
        sum += shifted ^ (shifted >> 5);
        uint32_t d = o[j].key * (j + 3u) + o[j].bias;
        distance += d < o[j].min ? o[j].min : d;
    }
    return (sum[0] + sum[2]) ^ (sum[1] + sum[3]) ^ distance;
}
#define ROW(M,G) M(G,0) M(G,1) M(G,2) M(G,3) M(G,4) M(G,5) M(G,6) M(G,7) \
                 M(G,8) M(G,9) M(G,10) M(G,11) M(G,12) M(G,13) M(G,14) M(G,15)
#define SET(M) ROW(M,0) ROW(M,1) ROW(M,2) ROW(M,3) ROW(M,4) ROW(M,5) ROW(M,6) ROW(M,7) \
               ROW(M,8) ROW(M,9) ROW(M,10) ROW(M,11) ROW(M,12) ROW(M,13) ROW(M,14) ROW(M,15) \
               ROW(M,16) ROW(M,17) ROW(M,18) ROW(M,19) ROW(M,20) ROW(M,21) ROW(M,22) ROW(M,23) \
               ROW(M,24) ROW(M,25) ROW(M,26) ROW(M,27) ROW(M,28) ROW(M,29) ROW(M,30) ROW(M,31)
#define DEFINE(G,I) static __attribute__((noinline)) uint32_t draw_##G##_##I(const Object *o, uint32_t view) { \
    return tile(o, view, G * Tiles + I); \
}
SET(DEFINE)
#define ENTRY(G,I) draw_##G##_##I,
static Kernel const draws[Groups * Tiles] = { SET(ENTRY) };

static uint32_t sample(uint32_t *s) {
    *s = *s * 1664525u + 1013904223u;
    return *s >> 3;
}

static void setup(void) {
    uint32_t seed = 29041;
    for (unsigned g = 0; g < Groups; ++g)
        for (unsigned i = 0; i < Tiles; ++i)
            for (unsigned j = 0; j < Objects; ++j) {
                Object *p = &scene[g][i][j];
                for (unsigned c = 0; c < 4; ++c) {
                    p->pos[c] = sample(&seed);
                    p->scale[c] = sample(&seed);
                }
                p->mask = sample(&seed) >> 16;
                p->key = sample(&seed);
                p->min = sample(&seed) << 3;
                p->bias = sample(&seed);
            }
}

static uint32_t reference(unsigned g, unsigned turned) {
    uint32_t result = 0;
    for (unsigned k = 0; k < Visible; ++k) {
        unsigned i = k + (turned ? Tiles - Visible : 0);
        uint32_t id = g * Tiles + i, depth = id;
        uint32_t lanes[] = {id, id + 6, id + 12, id + 18};
        for (unsigned j = 0; j < Objects; ++j) {
            const Object *p = &scene[g][i][j];
            if (!((p->mask >> turned) & 1)) continue;
            for (unsigned c = 0; c < 4; ++c) {
                uint32_t v = p->scale[c] * (j + id + 1) + p->pos[c];
                lanes[c] += (v >> 5) ^ v;
            }
            uint32_t d = p->bias + (j + 3) * p->key;
            depth += d > p->min ? d : p->min;
        }
        result += depth ^ (lanes[1] + lanes[3]) ^ (lanes[2] + lanes[0]);
    }
    return result;
}

static __attribute__((noinline)) void run(unsigned g, unsigned phase) {
    unsigned n = (phase & 1) ? Rounds : 1, turned = phase == 2 || phase == 3;
    unsigned first = turned ? Tiles - Visible : 0;
    uint32_t sum = 0;
    uint64_t t = now();
    for (unsigned r = 0; r < n; ++r)
        for (unsigned i = first; i < first + Visible; ++i)
            sum += draws[g * Tiles + i](scene[g][i], 1u << turned);
    uint64_t end = now();
    if (end < t) exit(2);
    elapsed[g][phase] = end - t;
    values[g][phase] = sum;
}

static FILE *output(void) {
#ifdef _WIN32
    wchar_t path[32768];
    DWORD n = GetModuleFileNameW(NULL, path, 32768);
    static const wchar_t suffix[] = L".view.csv";
    if (!n || n >= 32768 - sizeof(suffix)/sizeof(wchar_t)) return NULL;
    memcpy(path + n, suffix, sizeof(suffix));
    HANDLE h = CreateFileW(path, GENERIC_WRITE, 0, NULL, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, NULL);
    if (h == INVALID_HANDLE_VALUE) return NULL;
    int fd = _open_osfhandle((intptr_t)h, _O_BINARY | _O_WRONLY);
    if (fd == -1) {
        CloseHandle(h);
        return NULL;
    }
    FILE *file = _fdopen(fd, "wb");
    if (!file) _close(fd);
    return file;
#else
    return stdout;
#endif
}

int main(void) {
    uint64_t frequency = 1000000000;
#ifdef _WIN32
    LARGE_INTEGER f;
    if (!QueryPerformanceFrequency(&f) || f.QuadPart < 1) return 2;
    frequency = (uint64_t)f.QuadPart;
#endif
    setup();
    for (unsigned g = 0; g < Groups; ++g)
        for (unsigned p = 0; p < Phases; ++p) run(g, p);
    for (unsigned g = 0; g < Groups; ++g)
        for (unsigned p = 0; p < Phases; ++p) {
            unsigned n = (p & 1) ? Rounds : 1;
            if (values[g][p] != n * reference(g, p == 2 || p == 3)) return 3;
        }
    FILE *out = output();
    if (!out) return 4;
    fprintf(out, "group,phase,rounds,ticks,frequency,result\n");
    for (unsigned g = 0; g < Groups; ++g)
        for (unsigned p = 0; p < Phases; ++p)
            fprintf(out, "%u,%s,%u,%llu,%llu,%u\n", g, labels[p], (p & 1) ? Rounds : 1u,
                    (unsigned long long)elapsed[g][p], (unsigned long long)frequency, values[g][p]);
    int failed = ferror(out);
    return fclose(out) || failed ? 5 : 0;
}
