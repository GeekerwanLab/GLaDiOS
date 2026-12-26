// SPDX-License-Identifier: GPL-3.0-only
// No Wine process: use the app's actual shortcut and ownership code against
// regular files in an empty temporary prefix.
#include <assert.h>
#include "BCDStartMenu.c"

static void put(const char *path, const void *data, size_t count) {
    int fd = open(path, O_WRONLY | O_CREAT | O_EXCL, 0600);
    assert(fd >= 0 && write(fd, data, count) == (ssize_t)count);
    assert(!close(fd));
}

static void expect(const char *path, const void *data, size_t count) {
    uint8_t actual[LNK_FILE_MAX + 1];
    assert(read_plain(path, actual) == (long)count);
    assert(!memcmp(actual, data, count));
}

int main(int argc, char **argv) {
    assert(argc == 2 && !mkdir(argv[1], 0700) && !chdir(argv[1]));
    assert(make_folders(".", STARTMENU_REL "/Programs/BCD Runtimes"));
    assert(make_folders(".", "bundle/arm64ec-windows"));
    put("bundle/arm64ec-windows/bcd-runtimes-x64.exe", "fixture", 7);
    const char *old = STARTMENU_REL "/Programs/BCD Runtimes/OpenAL.lnk";
    const char *current = STARTMENU_REL "/Programs/GLaDiOS Runtimes/OpenAL.lnk";
    const char *target = "C:\\windows\\system32\\bcd-runtimes-x64.exe";
    const bcd_start_entry *entry = NULL;
    for (size_t i = 0; i < bcd_start_all_count(); i++) {
        const bcd_start_entry *item = bcd_start_all_entry(i);
        if (!strcmp(item->name, "OpenAL")) entry = item;
        assert(!strstr(item->folder, "BCD"));
        assert(!strstr(item->description, "BCD"));
    }
    assert(entry && !strcmp(entry->folder, "Programs/GLaDiOS Runtimes"));
    uint8_t legacy[LNK_FILE_MAX], now[LNK_FILE_MAX];
    size_t len = build_marked_link("[BCD] ", target, entry->arguments, NULL, entry->description, legacy, sizeof legacy);
    size_t size = bcd_lnk_build(target, entry->arguments, NULL, entry->description, now, sizeof now);
    assert(len && size && size != len);
    assert(bcd_lnk_owner(legacy, len) == 1 && bcd_lnk_owner(now, size) == 1);

    // A foreign destination rules out retirement at the former location.
    put(old, legacy, len);
    assert(make_folders(".", STARTMENU_REL "/Programs/GLaDiOS Runtimes"));
    put(current, "other", 5);
    assert(bcd_startmenu_install(".", "bundle").foreign == 1);
    expect(old, legacy, len);
    expect(current, "other", 5);
    assert(!unlink(current));

    // After a successful upgrade the one exact managed shortcut is gone.
    assert(bcd_startmenu_install(".", "bundle").retired == 1);
    assert(access(old, F_OK) != 0 && errno == ENOENT);
    expect(current, now, size);
    assert(!bcd_startmenu_install(".", "bundle").written);

    // A marker alone must never authorize removing a customized legacy link.
    assert(make_folders(".", STARTMENU_REL "/Programs/BCD Runtimes"));
    legacy[len - 5] ^= 1;
    put(old, legacy, len);
    assert(!bcd_startmenu_install(".", "bundle").retired);
    expect(old, legacy, len);
    assert(!unlink(old));

    assert(!rmdir(STARTMENU_REL "/Programs/BCD Runtimes"));
    assert(!mkdir("unrelated", 0700));
    legacy[len - 5] ^= 1;
    put("unrelated/OpenAL.lnk", legacy, len);
    char absolute[PATH_MAX];
    assert(realpath("unrelated", absolute));
    assert(!symlink(absolute, STARTMENU_REL "/Programs/BCD Runtimes"));
    assert(!bcd_startmenu_install(".", "bundle").retired);
    expect("unrelated/OpenAL.lnk", legacy, len);
    puts("PASS Windows tool branding, repeat install, foreign links, user edits and symlinks");
}
