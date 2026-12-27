/* Keys: from the numbers of the USB standard, which iOS gives, to those of a Mac's keyboard. */
#pragma once
#import <Foundation/Foundation.h>
int kit_key(long usage);                                        /* -1: a Mac has no such key */
int kit_key_windows(int vk);                                    /* from Windows' virtual keys, which the app's controls use; or -1 */
NSUInteger kit_modifier(unsigned short key);                    /* the low bit of its side, or 0 */
NSString *kit_text(unsigned short key, NSString *said);         /* what a Mac says for arrows, function keys and the like */
SEL kit_command(unsigned short key);
unsigned short kit_key_of(NSString *text, BOOL *shift);
unichar kit_letter(unsigned short key, BOOL shift);             /* on a US keyboard, or 0 */
