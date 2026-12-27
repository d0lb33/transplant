/* Block-compressed pictures (BC1 to BC5 and BC7) for a GPU without them. See Blocks.c. */
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
/* kind: 1 to 5, 7. 14 and 15 are BC4 and BC5 with signs. */
int blocks_in(int kind);                            /* bytes of a block of 4 x 4 pixels */
int blocks_out(int kind);                           /* bytes of a pixel after it: 4, 2 or 1 */
void blocks_decode(int kind, const uint8_t *from, size_t from_row, uint8_t *to, size_t to_row, int width, int height);
