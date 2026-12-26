// Exercise the actual supervisor with deterministic Win32 test doubles. Build
// with -fshort-wchar, including on Apple Silicon, no Wine process needed.
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stddef.h>
#define WINAPI
#define CALLBACK
#define TRUE 1
#define FALSE 0
#define GENERIC_READ 1
#define GENERIC_WRITE 2
#define CREATE_ALWAYS 1
#define OPEN_EXISTING 2
#define FILE_ATTRIBUTE_NORMAL 1
#define MOVEFILE_REPLACE_EXISTING 1
#define CREATE_SUSPENDED 4
#define INFINITE UINT32_MAX
#define ERROR_INVALID_NAME 123
#define ERROR_INVALID_DATA 13
#define INVALID_HANDLE_VALUE NULL
#define WAIT_OBJECT_0 0
#define WAIT_TIMEOUT 258
#define WM_CLOSE 16
#define INVALID_FILE_ATTRIBUTES UINT32_MAX
#define JobObjectBasicAccountingInformation 1
#define ARRAYSIZE(a) (sizeof(a)/sizeof(*(a)))

typedef int BOOL;
typedef wchar_t WCHAR;
typedef uint32_t DWORD;
typedef void *HANDLE;
typedef unsigned HWND;
typedef intptr_t LPARAM;
typedef struct { DWORD cb; } STARTUPINFOW;
typedef struct { HANDLE hProcess, hThread; DWORD dwProcessId; } PROCESS_INFORMATION;
typedef struct { DWORD ActiveProcesses; } JOBOBJECT_BASIC_ACCOUNTING_INFORMATION;

enum scenario { NORMAL, UNSUPPORTED, MISSING, RESUME_ERROR, NO_JOB, TRUNCATED, RUN_CHILDREN, CLOSE_WINDOW } mode;
static int handles[4], snapshots, resumed, attached, closed, stopped, deleted, polls;
static DWORD states[4], codes[4];
static int waits, requests, sent;
static const WCHAR request[] = L"\x4449\x3154" L"C:\\游戏 & mods\\日本語.exe\0C:\\游戏 & mods\0\"one two\" & three";
static BOOL same(const WCHAR *s, const WCHAR *t) {
    while (*s && *s == *t) { s++; t++; }
    return *s == *t;
}
static DWORD GetModuleFileNameW(HANDLE h, WCHAR *out, DWORD capacity) {
    const WCHAR file[] = L"C:\\Session\\GLaDiOSToolHost.exe";
    assert(!h && capacity >= ARRAYSIZE(file));
    memcpy(out,file,sizeof(file));
    return ARRAYSIZE(file)-1;
}
static BOOL SetCurrentDirectoryW(const WCHAR *path) { return same(path,L"C:\\Session\\"); }
static DWORD GetLastError(void) { return 2; }
static HANDLE CreateFileW(const WCHAR *name, DWORD access, int shared, void *sec, DWORD mode, DWORD attr, void *tmpl) {
    assert(!shared && !sec && !tmpl && attr == FILE_ATTRIBUTE_NORMAL);
    if (access == GENERIC_READ) assert(same(name,L"request") && mode == OPEN_EXISTING);
    else assert(access == GENERIC_WRITE && same(name,L"status.tmp") && mode == CREATE_ALWAYS);
    return &handles[0];
}
static BOOL ReadFile(HANDLE f, void *out, DWORD n, DWORD *got, void *overlap) {
    assert(f == handles && !overlap && n <= sizeof(request));
    *got = n;
    memcpy(out,request,n);
    return TRUE;
}
static DWORD GetFileSize(HANDLE f, void *high) {
    assert(f == handles && !high);
    return sizeof(request) - (mode == TRUNCATED ? 2 : 0);
}
static BOOL WriteFile(HANDLE f, const void *in, DWORD n, DWORD *put, void *overlap) {
    const DWORD *v = in;
    assert(f == handles && !overlap && n == 12 && v[0] == 0x31544449 && snapshots < 4);
    states[snapshots] = v[1]; codes[snapshots] = v[2]; *put = n;
    return TRUE;
}
static BOOL MoveFileExW(const WCHAR *from, const WCHAR *to, DWORD which) {
    assert(which == MOVEFILE_REPLACE_EXISTING && same(from,L"status.tmp") && same(to,L"status"));
    snapshots++;
    return TRUE;
}
static BOOL DeleteFileW(const WCHAR *s) {
    if (same(s,L"close")) { assert(mode == CLOSE_WINDOW && !requests); requests++; return TRUE; }
    assert(same(s,L"request")); deleted++; return TRUE;
}
static DWORD GetFileAttributesW(const WCHAR *s) {
    assert(same(s,L"close"));
    return mode == CLOSE_WINDOW && waits == 2 ? FILE_ATTRIBUTE_NORMAL : INVALID_FILE_ATTRIBUTES;
}
static void GetWindowThreadProcessId(HWND window, DWORD *pid) { *pid = window == 1 ? 92 : 77; }
static BOOL IsWindowEnabled(HWND window) { return window != 2; }
static BOOL IsWindowVisible(HWND window) { return window != 3; }
static BOOL PostMessageW(HWND window, int msg, int w, int l) {
    assert(window == 4 && msg == WM_CLOSE && !w && !l && requests == 1 && sent == 0);
    sent++; return TRUE;
}
static void EnumWindows(BOOL (*callback)(HWND, LPARAM), LPARAM owner) {
    for (unsigned i = 1; i <= 5; ++i) if (!callback(i, owner)) break;
}
static HANDLE CreateJobObjectW(void *s, void *name) {
    assert(!s && !name);
    return mode != NO_JOB ? &handles[1] : NULL;
}
static BOOL CreateProcessW(const WCHAR *exe, WCHAR *cmd, void *a, void *b, BOOL inherit,
                           DWORD flags, void *env, const WCHAR *cwd, STARTUPINFOW *si, PROCESS_INFORMATION *pi) {
    assert(deleted && !a && !b && !inherit && !env && flags == CREATE_SUSPENDED && si->cb == sizeof(*si));
    assert(same(exe,L"C:\\游戏 & mods\\日本語.exe") && same(cwd,L"C:\\游戏 & mods"));
    assert(same(cmd,L"\"C:\\游戏 & mods\\日本語.exe\" \"one two\" & three"));
    if (mode == MISSING) return FALSE;
    pi->hProcess = &handles[2]; pi->hThread = &handles[3];
    pi->dwProcessId = 77;
    return TRUE;
}
static BOOL AssignProcessToJobObject(HANDLE job, HANDLE process) {
    assert(job == &handles[1] && process == &handles[2] && !resumed);
    attached++;
    return TRUE;
}
static DWORD ResumeThread(HANDLE thread) {
    assert(thread == &handles[3] && (attached || mode == NO_JOB));
    resumed++;
    return mode == RESUME_ERROR ? (DWORD)-1 : 1;
}
static BOOL TerminateProcess(HANDLE process, DWORD code) {
    assert(mode == RESUME_ERROR && code == 2 && process == &handles[2]);
    stopped++;
    return TRUE;
}
static DWORD WaitForSingleObject(HANDLE p, DWORD interval) {
    assert(p == &handles[2] && interval == 500 && resumed && states[0] == 1);
    if (mode == CLOSE_WINDOW && ++waits < 4) return WAIT_TIMEOUT;
    return WAIT_OBJECT_0;
}
static BOOL GetExitCodeProcess(HANDLE p, DWORD *code) {
    assert(p == &handles[2]); *code = 3010; return TRUE;
}
static BOOL QueryInformationJobObject(HANDLE j, int key, JOBOBJECT_BASIC_ACCOUNTING_INFORMATION *i,
                                      DWORD n, void *unused) {
    assert(j == &handles[1] && key == 1 && n == sizeof(*i) && !unused);
    if (mode == UNSUPPORTED) return FALSE;
    i->ActiveProcesses = mode == RUN_CHILDREN && polls++ < 3;
    return TRUE;
}
static void Sleep(int ms) { assert(mode == RUN_CHILDREN && ms == 250); }
static BOOL CloseHandle(HANDLE f) { if (f != handles) closed++; return TRUE; }
static void ExitProcess(DWORD code) { exit((int)code); }
#include "../../Runtime/Files/ToolHost.c"

int main(void) {
    for (mode = NORMAL; mode <= CLOSE_WINDOW; mode++) {
        waits = requests = sent = 0;
        snapshots = attached = resumed = stopped = deleted = polls = closed = 0;
        DWORD rc = run();
        assert(deleted == 1);
        assert(sent == (mode == CLOSE_WINDOW));
        if (mode == TRUNCATED || mode == MISSING || mode == RESUME_ERROR) {
            assert(rc == (mode == TRUNCATED ? 13 : 2) && snapshots == 1 && states[0] == FAILED && codes[0] == rc);
            assert((mode == RESUME_ERROR) == stopped);
            assert(closed == (mode == TRUNCATED ? 0 : mode == MISSING ? 1 : 3));
            continue;
        }
        assert(snapshots == (mode == RUN_CHILDREN ? 3 : 2) && states[0] == RUNNING);
        if (mode == RUN_CHILDREN) assert(states[1] == CHILDREN && codes[1] == 3010 && polls == 4);
        assert(states[snapshots-1] == (mode == UNSUPPORTED || mode == NO_JOB ? UNTRACKED : EXITED));
        assert(rc == 3010 && codes[snapshots-1] == rc && closed == (mode == NO_JOB ? 2 : 3));
    }
    puts("ToolHost supervisor: 8 launch, child, graceful close, error and fallback scenarios passed");
}
