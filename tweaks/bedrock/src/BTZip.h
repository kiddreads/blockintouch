// A small zip writer (deflate, no zip64) for exporting a world as .mcworld. AGPL-3.0.
#include <stddef.h>

/// Zips the contents of `directory` (its files at the zip's root) into `output`.
/// Returns 0, or -1 with a message in `error`; a partial `output` is removed.
int BTTZipDirectory(const char *directory, const char *output, char *error, size_t errorLength);
