#include <SQLCipher/sqlite3.h>
#include <stdio.h>

static int row(void *kind, int count, char **values, char **names) {
    (void)names;
    printf("%s", (const char *)kind);
    for (int i = 0; i < count; i++) printf("\t%s", values[i] ? values[i] : "-");
    printf("\n");
    return 0;
}

int main(int count, char **words) {
    if (count != 3) return 2;
    sqlite3 *history;
    char key[128];
    snprintf(key, sizeof key, "PRAGMA key = \"x'%s'\"", words[2]);
    if (sqlite3_open_v2(words[1], &history, SQLITE_OPEN_READWRITE, 0) || sqlite3_exec(history, key, 0, 0, 0)) return 3;
    const char *moments = "SELECT rowid, printf('%.3f', timestamp), app_name, window_title FROM moments ORDER BY timestamp";
    const char *frames = "SELECT id, printf('%.3f', captured_at), coalesce(moment_rowid, 0) FROM frames ORDER BY captured_at";
    if (sqlite3_exec(history, moments, row, "MOMENT", 0) || sqlite3_exec(history, frames, row, "PICTURE", 0)) {
        fprintf(stderr, "%s\n", sqlite3_errmsg(history));
        return 4;
    }
    return 0;
}
