/* Signs a game's library on the device, so that iOS loads it. The certificate is the player's own, the one Transplant itself
 * was signed with: iOS loads a library only when its team is the app's. Its key stays in the keychain of this app. */
#pragma once
#import <Foundation/Foundation.h>

/* The team this app is signed for, or nil when it has none (a simulator, or signed for this Mac only). */
NSString *daisy_sign_team(void);
/* The app ID of this app, which everything here is signed under, or nil. */
NSString *daisy_sign_app(void);
/* The name on the certificate that is kept, or nil. */
NSString *daisy_sign_name(void);
/* The last day it is good for, or nil. */
NSDate *daisy_sign_until(void);
/* Takes the certificate and key out of a .p12 and keeps them. The file and the password are not kept. */
BOOL daisy_sign_keep(NSData *p12, NSString *password, NSError **error);
void daisy_sign_forget(void);
/* Whether a file was signed with the certificate that is kept now. */
BOOL daisy_signed(NSURL *library);
/* Signs library in place: a new file takes its place once it is complete. Without a team it gets a signature that names
 * nobody, which is enough for a simulator. */
BOOL daisy_sign(NSURL *library, NSString *identifier, NSError **error);
