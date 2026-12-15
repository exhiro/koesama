#pragma once
#include <stdint.h>
// engine/sudachi/src/lib.rs の C の窓口
typedef struct Handle KDSudachi;
KDSudachi *kd_sudachi_open(const char *dictionary);
char *kd_sudachi_tokenize(KDSudachi *handle, const char *text);
char *kd_sudachi_pos(KDSudachi *handle, uint16_t id);
void kd_sudachi_free(char *s);
void kd_sudachi_close(KDSudachi *handle);
