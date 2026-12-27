// mac_files_main came <package> | collect <package> <root> [newer package] | place <package> <root>
#import "MacFiles.h"
int main(int c, char **a) { @autoreleasepool {
    NSURL *(^u)(int) = ^(int i) { return i < c ? [NSURL fileURLWithPath:@(a[i])] : nil; };
    if (!strcmp(a[1], "came")) daisy_mac_came(u(2));
    else if (!strcmp(a[1], "collect")) daisy_mac_collect(u(2), u(3), u(4));
    else daisy_mac_place(u(2), u(3));
    return 0;
} }
