// SPDX-License-Identifier: GPL-3.0-only
// Temporary Wine desktop child. One local UTF-16 request, no command
// interpreter, no IPC listener and no parameters in the session log.
#define WIN32_LEAN_AND_MEAN
#ifdef _WIN32
#include <windows.h>
#endif

enum stage { RUNNING = 1, CHILDREN, EXITED, FAILED, UNTRACKED };
static WCHAR input[8192], command[8192];
static const DWORD magic = 0x31544449; // IDT1, little endian

static void report(DWORD stage, DWORD code)
{
    const DWORD data[3] = {magic, stage, code};
    DWORD written = 0;
    HANDLE file = CreateFileW(L"status.tmp", GENERIC_WRITE, 0, NULL, CREATE_ALWAYS,
                              FILE_ATTRIBUTE_NORMAL, NULL);
    if (file == INVALID_HANDLE_VALUE) return;
    BOOL ok = WriteFile(file, data, sizeof(data), &written, NULL);
    CloseHandle(file);
    if (ok && written == sizeof(data))
        MoveFileExW(L"status.tmp", L"status", MOVEFILE_REPLACE_EXISTING);
}

static DWORD fail(DWORD error)
{
    report(FAILED, error);
    return error;
}

static WCHAR *field(WCHAR **cursor, WCHAR *end)
{
    WCHAR *start = *cursor;
    while (*cursor < end && **cursor != 0) ++*cursor;
    if (*cursor >= end) return NULL;
    ++*cursor;
    return start;
}

// Alt+F4 may be consumed by the desktop shell or a game engine. On an
// explicit request from the session menu, ask the topmost enabled window
// of the original process to close. Let the program present its own prompt.
static BOOL CALLBACK close_window(HWND window, LPARAM owner)
{
    DWORD pid = 0;
    GetWindowThreadProcessId(window, &pid);
    if (pid != (DWORD)owner || !IsWindowVisible(window) || !IsWindowEnabled(window))
        return TRUE;
    return !PostMessageW(window, WM_CLOSE, 0, 0);
}

static DWORD run(void)
{
    DWORD size, n = GetModuleFileNameW(NULL, command, ARRAYSIZE(command));
    if (!n || n >= ARRAYSIZE(command)) return ERROR_INVALID_NAME;
    while (n && command[n-1] != L'\\') --n;
    if (!n) return ERROR_INVALID_NAME;
    command[n] = 0;
    if (!SetCurrentDirectoryW(command)) return GetLastError();

    HANDLE file = CreateFileW(L"request", GENERIC_READ, 0, NULL, OPEN_EXISTING,
                              FILE_ATTRIBUTE_NORMAL, NULL);
    if (file == INVALID_HANDLE_VALUE) return fail(GetLastError());
    DWORD length = GetFileSize(file, NULL);
    BOOL read = length < sizeof(input) && ReadFile(file, input, length, &size, NULL);
    CloseHandle(file);
    DeleteFileW(L"request");
    if (!read || size != length || size < 10 || (size & 1) ||
        input[0] != 0x4449 || input[1] != 0x3154) return fail(ERROR_INVALID_DATA);
    WCHAR *pos = input + 2, *end = input + size / sizeof(WCHAR);
    WCHAR *exe = field(&pos, end);
    WCHAR *cwd = field(&pos, end);
    WCHAR *args = field(&pos, end);
    if (!exe || !cwd || !args || !*exe || !*cwd || pos != end) return fail(ERROR_INVALID_DATA);

    WCHAR *out = command;
    *out++ = L'"';
    for (WCHAR *p = exe; *p; p++) {
        if (*p == L'"') return fail(ERROR_INVALID_NAME);
        *out++ = *p;
    }
    *out++ = L'"';
    if (*args) *out++ = L' ';
    while (*args) *out++ = *args++;
    *out = 0;

    // Launch suspended only to put the process and its future children in
    // the same ordinary Windows job before a bootstrapper can exit.
    HANDLE job = CreateJobObjectW(NULL, NULL);
    STARTUPINFOW si = {0};
    PROCESS_INFORMATION pi = {0};
    si.cb = sizeof(si);
    if (!CreateProcessW(exe, command, NULL, NULL, FALSE, CREATE_SUSPENDED,
                        NULL, cwd, &si, &pi)) {
        DWORD error = GetLastError();
        if (job) CloseHandle(job);
        return fail(error);
    }
    BOOL tracked = job && AssignProcessToJobObject(job, pi.hProcess);
    if (ResumeThread(pi.hThread) == (DWORD)-1) {
        DWORD error = GetLastError();
        TerminateProcess(pi.hProcess, error);
        CloseHandle(pi.hThread);
        CloseHandle(pi.hProcess);
        if (job) CloseHandle(job);
        return fail(error);
    }
    CloseHandle(pi.hThread);
    report(RUNNING, 0);
    DWORD code = 0;
    DWORD status;
    while ((status = WaitForSingleObject(pi.hProcess, 500)) == WAIT_TIMEOUT) {
        if (GetFileAttributesW(L"close") != INVALID_FILE_ATTRIBUTES && DeleteFileW(L"close"))
            EnumWindows(close_window, (LPARAM)pi.dwProcessId);
    }
    BOOL ended = status == WAIT_OBJECT_0 && GetExitCodeProcess(pi.hProcess, &code);
    if (!ended) code = GetLastError();
    CloseHandle(pi.hProcess);
    BOOL waiting = FALSE;
    while (ended && tracked) {
        JOBOBJECT_BASIC_ACCOUNTING_INFORMATION info;
        if (!QueryInformationJobObject(job, JobObjectBasicAccountingInformation,
                                       &info, sizeof(info), NULL)) {
            tracked = FALSE;
            break;
        }
        if (info.ActiveProcesses == 0) break;
        if (!waiting) report(CHILDREN, code);
        waiting = TRUE;
        Sleep(250);
    }
    if (job) CloseHandle(job);
    report(!ended ? FAILED : tracked ? EXITED : UNTRACKED, code);
    return code;
}

void WINAPI tool_start(void)
{
    ExitProcess(run());
}
