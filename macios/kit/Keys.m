#import "Keys.h"

// by usage, from 4
static const signed char keys[] = {
    0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6,       // A to Z
    18, 19, 20, 21, 23, 22, 26, 28, 25, 29,                                                             // 1 to 0
    36, 53, 51, 48, 49, 27, 24, 33, 30, 42, 42, 41, 39, 50, 43, 47, 44, 57,                             // Return to Caps Lock
    122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111,                                             // F1 to F12
    105, 107, 113, 114, 115, 116, 117, 119, 121, 124, 123, 125, 126,                                    // Print Screen to the arrows
    71, 75, 67, 78, 69, 76, 83, 84, 85, 86, 87, 88, 89, 91, 92, 82, 65, 10, 110 };                      // the keypad, the key beside Shift, Menu
int kit_key(long usage) {
    if (usage >= 4 && usage < 4 + (long)sizeof keys) return keys[usage - 4];
    static const signed char sides[] = {59, 56, 58, 55, 62, 60, 61, 54};      // Control, Shift, Option, Command, left then right
    if (usage >= 224 && usage < 232) return sides[usage - 224];
    return -1;
}
int kit_key_windows(int vk) {
    static const struct { short vk; signed char key; } others[] = {
        {0x08,51},{0x09,48},{0x0d,36},{0x10d,76},{0x10,56},{0x11,59},{0x12,58},{0x14,57},{0x1b,53},{0x20,49},{0x21,116},{0x22,121},{0x23,119},{0x24,115},
        {0x25,123},{0x26,126},{0x27,124},{0x28,125},{0x2d,114},{0x2e,117},{0x5b,55},{0x5c,54},{0x5d,110},{0xa0,56},{0xa1,60},{0xa2,59},{0xa3,62},{0xa4,58},{0xa5,61},
        {0x60,82},{0x61,83},{0x62,84},{0x63,85},{0x64,86},{0x65,87},{0x66,88},{0x67,89},{0x68,91},{0x69,92},{0x6a,67},{0x6b,69},{0x6d,78},{0x6e,65},{0x6f,75},{0x90,71},{0xe2,10},
        {0x70,122},{0x71,120},{0x72,99},{0x73,118},{0x74,96},{0x75,97},{0x76,98},{0x77,100},{0x78,101},{0x79,109},{0x7a,103},{0x7b,111},
        {0x2c,105},{0x91,107},{0x13,113},{0xba,41},{0xbb,24},{0xbc,43},{0xbd,27},{0xbe,47},{0xbf,44},{0xc0,50},{0xdb,33},{0xdc,42},{0xdd,30},{0xde,39}};
    for (int i = 0; i < (int)(sizeof others / sizeof *others); i++) if (others[i].vk == vk) return others[i].key;
    BOOL letter = vk >= 'A' && vk <= 'Z';
    if (!letter && !(vk >= '0' && vk <= '9')) return -1;
    BOOL shift;
    return kit_key_of([NSString stringWithFormat:@"%c", letter ? vk + 32 : vk], &shift);
}
NSUInteger kit_modifier(unsigned short key) {
    switch (key) {
        case 59: return 0x1; case 56: return 0x2; case 60: return 0x4; case 55: return 0x8; case 54: return 0x10;
        case 58: return 0x20; case 61: return 0x40; case 62: return 0x2000; case 57: return 0x10000;
        default: return 0;
    }
}
static unichar special(unsigned short key) {
    static const unsigned short f[] = {122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113};
    for (int i = 0; i < (int)(sizeof f / sizeof *f); i++) if (f[i] == key) return 0xF704 + i;
    switch (key) {
        case 126: return 0xF700; case 125: return 0xF701; case 123: return 0xF702; case 124: return 0xF703;
        case 117: return 0xF728; case 115: return 0xF729; case 119: return 0xF72B; case 116: return 0xF72C; case 121: return 0xF72D; case 114: return 0xF746;
        case 36: return '\r'; case 76: return 3; case 53: return 27; case 51: return 0x7F; case 48: return '\t'; case 71: return 0xF739;
        default: return 0;
    }
}
NSString *kit_text(unsigned short key, NSString *said) {
    unichar c = special(key);
    return c ? [NSString stringWithCharacters:&c length:1] : said ?: @"";
}
SEL kit_command(unsigned short key) {
    switch (key) {
        case 36: case 76: return NSSelectorFromString(@"insertNewline:");
        case 48: return NSSelectorFromString(@"insertTab:");
        case 51: return NSSelectorFromString(@"deleteBackward:");
        case 117: return NSSelectorFromString(@"deleteForward:");
        case 53: return NSSelectorFromString(@"cancelOperation:");
        case 123: return NSSelectorFromString(@"moveLeft:");
        case 124: return NSSelectorFromString(@"moveRight:");
        case 125: return NSSelectorFromString(@"moveDown:");
        case 126: return NSSelectorFromString(@"moveUp:");
        case 115: return NSSelectorFromString(@"moveToBeginningOfLine:");
        case 119: return NSSelectorFromString(@"moveToEndOfLine:");
        default: return special(key) >= 0xF700 ? NSSelectorFromString(@"noop:") : NULL;
    }
}
static const char *plain = "asdfhgzxcv\247" "bqweryt123465=97-80]ou[ip\rlj'k;\\,/nm.\t `";
static const char *upper = "ASDFHGZXCV\261" "BQWERYT!@#$^%+(&_*)}OU{IP\rLJ\"K:|<?NM>\t ~";
static const char keypad[] = ".\0*\0+\0\0\0\0\0/\0\0-\0\0=01234567\0" "89";               // from 65
unichar kit_letter(unsigned short key, BOOL shift) {
    if (key >= 65 && key < 65 + sizeof keypad) return (unsigned char)keypad[key - 65];
    return key <= 50 ? (unsigned char)(shift ? upper : plain)[key] : 0;
}
unichar kit_layout(unsigned short key, BOOL shift) {
    switch (key) {
        case 51: return 8; case 52: case 76: return 3; case 53: case 71: return 27; case 117: return 0x7F;
        case 114: return 5; case 115: return 1; case 116: return 11; case 119: return 4; case 121: return 12;
        case 123: return 0x1C; case 124: return 0x1D; case 125: return 0x1F; case 126: return 0x1E;
        case 66: return shift ? '*' : 0x1D; case 70: return shift ? '+' : 0x1C; case 72: return shift ? '=' : 0x1F; case 77: return shift ? '/' : 0x1E;
    }
    return key >= 96 && key <= 122 ? 0x10 : kit_letter(key, shift);     // the function keys
}
unsigned short kit_key_of(NSString *text, BOOL *shift) {
    unichar c = text.length == 1 ? [text characterAtIndex:0] : 0;
    for (int s = 0; c && s < 2; s++) for (unsigned short k = 0; k <= 50; k++) if (kit_letter(k, s) == c) { *shift = s; return k; }
    *shift = NO;
    return 10;          // a character that no key of this layout types: the one beside Shift, not A
}
