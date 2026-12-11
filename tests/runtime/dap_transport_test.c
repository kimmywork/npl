#define _POSIX_C_SOURCE 200809L
#include "dap.h"
#include "dap-json.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int check_frame(const char *wire, const char *expected)
{
    FILE *file = tmpfile();
    if (!file || fputs(wire, file) == EOF || fseek(file, 0, SEEK_SET)) return 0;
    char *body = NULL;
    size_t len;
    int rc = dap_io_read_frame(fileno(file), -1, &body, &len);
    int ok = expected ? rc == 0 && len == strlen(expected) && !memcmp(body, expected, len)
                      : rc < 0;
    if (!ok) fprintf(stderr, "unexpected frame result %d for %s\n", rc, wire);
    free(body);
    fclose(file);
    return ok;
}

int main(int argc, char **argv)
{
    if (argc == 2 && !strcmp(argv[1], "frames")) {
        return !(check_frame("CONTENT-Length:\t2 \r\n\r\n{}", "{}") &&
                 check_frame("Content-Length: 2x\n\n{}", NULL) &&
                 check_frame("Content-Length: -1\n\n", NULL) &&
                 check_frame("Content-Length: \n\n", NULL) &&
                 check_frame("Content-Length: 18446744073709551617\n\n", NULL) &&
                 check_frame("Content-Length: 0\nContent-Length: 2\n\n{}", NULL));
    }
    npl_runtime_init();
    if (argc == 1 && getchar() == EOF) return 1;
    npl_dap_shutdown();
    npl_dap_send_response(1, "late", 1, NULL, NULL);
    puts("shutdown complete");
    return 0;
}
