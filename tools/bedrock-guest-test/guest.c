// A stand-in for Minecraft's program: an ordinary executable with a C initializer and main().
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int initialized = 0;
__attribute__((constructor)) static void setup(void) { initialized = 7; }

int main(int argc, char **argv) {
    const char *home = getenv("HOME");
    printf("guest main: argc=%d initialized=%d home=%s\n", argc, initialized, home ? home : "(none)");
    return initialized == 7 && argc >= 2 && strcmp(argv[1], "--from-host") == 0 ? 42 : 1;
}
