/* The side of ios/Nearby.h that begins: pairing with another iPhone or iPad, and sending it games. app/transplant/Nearby.swift does the
 * same on a Mac. */
#pragma once
#import <Foundation/Foundation.h>
#import <Network/Network.h>

/* Pairs with the device at `to`. ask shows the number and says whether it is the same there. Not on the main queue: it waits for the
 * person. {id, name, model, key} or nil, with why "" if a person said no. */
NSDictionary *daisy_pair(nw_endpoint_t to, NSString *ident, NSString *name, NSString *model, BOOL (^ask)(NSString *other, NSString *number), dispatch_block_t agreed, void (^began)(dispatch_block_t stop), NSString **why);

@interface DaisyParcel : NSObject
@property(nonatomic) NSString *kind, *game, *abi;           /* "game" or "files" */
@property(nonatomic) unsigned long long room;               /* what it takes there in all, unpacked too */
@property(nonatomic, copy) NSURL *(^file)(void (^news)(unsigned long long done, unsigned long long total), NSError **error);     /* makes or finds it; its name is what the other device calls it */
@property(nonatomic, copy) dispatch_block_t over;           /* it is no longer needed */
@end

typedef NS_ENUM(int, DaisyOutIs) { OutPreparing, OutConnecting, OutWaiting, OutSending, OutChecking, OutPaused, OutDone, OutFailed };
/* One sending of a game. It goes on by itself after a lost connection, from where it was. Its properties are the main queue's, and
 * changed says when one is new. */
@interface DaisySending : NSObject
@property(nonatomic, readonly) NSDictionary *peer;          /* id, name, model, key */
@property(nonatomic, readonly) NSString *title, *game, *why;        /* why: it waits, or failed */
@property(nonatomic, readonly) DaisyOutIs is;
@property(nonatomic, readonly) unsigned long long done, total;
@property(nonatomic, readonly) double left;                 /* seconds, or 0 */
@property(nonatomic, readonly) int part, of;
@property(nonatomic, readonly) BOOL over;
- (instancetype)initWith:(NSArray<DaisyParcel *> *)parcels title:(NSString *)title to:(NSDictionary *)peer as:(NSString *)ident called:(NSString *)name at:(nw_endpoint_t (^)(void))at changed:(dispatch_block_t)changed;
- (void)pause;
- (void)resume;
- (void)cancel;
@end
