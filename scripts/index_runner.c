// Launcher for the nightly photo-index job (photo_index.sh install-nightly). macOS only lets a
// process read the Photos library if it, or the process responsible for it, has Full Disk Access,
// and launchd jobs don't inherit the app's. Granting it to this one small binary, rather than
// /bin/sh or uv, keeps the grant narrow. It spawns run_index.sh from the index folder as a child
// (not exec, which would make /bin/sh the responsible process again) and exits with its status.
// Rebuilding it changes its signature and loses the grant, so photo_index.sh builds it only once;
// run_index.sh beside it can be rewritten freely.
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/wait.h>

extern char **environ;

int main(void) {
    char script[1024];
    const char *dir = getenv("PHOTO_INDEX_DIR");
    if (dir && *dir)
        snprintf(script, sizeof script, "%s/run_index.sh", dir);
    else
        snprintf(script, sizeof script, "%s/Library/Application Support/photo-skill/index/run_index.sh", getenv("HOME"));
    char *argv[] = {"/bin/sh", script, NULL};
    pid_t pid;
    if (posix_spawn(&pid, "/bin/sh", NULL, NULL, argv, environ) != 0) {
        perror("posix_spawn");
        return 1;
    }
    int status;
    if (waitpid(pid, &status, 0) < 0) {
        perror("waitpid");
        return 1;
    }
    return WIFEXITED(status) ? WEXITSTATUS(status) : 1;
}
