/*
 * test-deadline.c — fail a program that runs past its deadline.
 *
 * Tools that spawn a program and wait for it (the test runner) have no way to
 * bound the wait portably: a lost wakeup or a deadlock inside the program
 * looks exactly like a slow program, and the whole job stalls until the CI
 * harness gives up. The child can bound itself instead: the runner puts a
 * deadline in NPL_TEST_DEADLINE_SECONDS, the child's runtime init arms it
 * here, and a program that overruns exits with a message and status 124
 * (what coreutils timeout uses) so the runner can name the file.
 *
 * Only an environment variable that the program itself did not set can arm
 * this, and the runner reads it at its own init before setting it for a
 * child, so the runner is never bounded by the tests' deadline.
 */
#include "npl.h"

#include <errno.h>
#include <stdlib.h>
#include <string.h>

#ifdef _WIN32
#include <windows.h>
#else
#include <signal.h>
#include <unistd.h>
#endif

#define NPL_DEADLINE_MESSAGE \
    "fatal: test deadline exceeded (NPL_TEST_DEADLINE_SECONDS)\n"

#define NPL_DEADLINE_MAX_SECONDS 3600L

#ifdef _WIN32
static DWORD WINAPI deadline_thread(LPVOID argument)
{
    DWORD seconds = (DWORD)(uintptr_t)argument;
    Sleep(seconds * 1000u);
    HANDLE error = GetStdHandle(STD_ERROR_HANDLE);
    DWORD written = 0;
    (void)WriteFile(error, NPL_DEADLINE_MESSAGE,
                    (DWORD)(sizeof(NPL_DEADLINE_MESSAGE) - 1), &written, NULL);
    ExitProcess(124);
    return 0;
}
#else
/* Async-signal-safe: write and _exit only. */
static void deadline_expired(int signal_number)
{
    (void)signal_number;
    ssize_t ignored = write(STDERR_FILENO, NPL_DEADLINE_MESSAGE,
                            sizeof(NPL_DEADLINE_MESSAGE) - 1);
    (void)ignored;
    _exit(124);
}
#endif

void npl_test_arm_deadline(void)
{
    const char *text = getenv("NPL_TEST_DEADLINE_SECONDS");
    if (!text || !*text) return;
    char *end = NULL;
    errno = 0;
    long seconds = strtol(text, &end, 10);
    if (errno != 0 || end == text || *end != '\0' || seconds <= 0 ||
        seconds > NPL_DEADLINE_MAX_SECONDS)
        return;
#ifdef _WIN32
    HANDLE thread = CreateThread(NULL, 0, deadline_thread,
                                 (LPVOID)(uintptr_t)seconds, 0, NULL);
    if (thread) CloseHandle(thread);
#else
    struct sigaction action;
    memset(&action, 0, sizeof(action));
    action.sa_handler = deadline_expired;
    sigemptyset(&action.sa_mask);
    if (sigaction(SIGALRM, &action, NULL) == 0)
        (void)alarm((unsigned)seconds);
#endif
}
