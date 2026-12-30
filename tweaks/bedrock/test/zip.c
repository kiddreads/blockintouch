// Runs the world zipper on a folder: zip <folder> <output>
#include <stdio.h>
#include "BTZip.h"
int main(int argc, char **argv) {
    char error[512] = "";
    if (argc != 3 || BTTZipDirectory(argv[1], argv[2], error, sizeof(error))) {
        fprintf(stderr, "%s\n", error);
        return 1;
    }
    return 0;
}
