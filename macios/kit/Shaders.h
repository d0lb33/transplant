/* Compiled shaders of a Mac, made fit for iOS. See Shaders.c. */
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
bool shaders_of_mac(const uint8_t *data, size_t size);
/* Changes data in place. Returns how many functions it changed, or -1 if it holds something unexpected. */
int shaders_for_ios(uint8_t *data, size_t size, bool simulator);
