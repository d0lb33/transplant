#pragma once
#import <Foundation/Foundation.h>

/* Paths in an installation are relative to its private, UUID-named directory.
   Profiles list enabled IDs, highest priority first. Changes take effect on cold launch. */
@interface DaisyMods : NSObject
@property(nonatomic, readonly) NSURL *root;
@property(nonatomic, readonly) NSDictionary<NSString *, NSDictionary *> *installed;
@property(nonatomic, readonly) NSDictionary<NSString *, NSArray<NSString *> *> *profiles;
@property(nonatomic, readonly) NSString *profile;
@property(nonatomic, readonly) NSArray<NSString *> *order;
@property(nonatomic, readonly) NSDictionary<NSString *, NSArray *> *conflicts;
- (instancetype)initWithRoot:(NSURL *)root;
/* Discover local packages without a document provider. The caller selects a
   returned URL to import. Scanning never activates or extracts anything. */
- (NSArray<NSURL *> *)pendingArchivesInDocuments:(NSURL *)documents error:(NSError **)error;
- (NSString *)installLocal:(NSURL *)archive error:(NSError **)error;
- (NSString *)install:(NSURL *)archive error:(NSError **)error;
- (BOOL)remove:(NSString *)uid error:(NSError **)error;
- (BOOL)setOrder:(NSArray *)ids error:(NSError **)error;
- (BOOL)selectProfile:(NSString *)name create:(BOOL)create error:(NSError **)error;
- (BOOL)deleteProfile:(NSString *)name error:(NSError **)error;
- (BOOL)mount:(NSError **)error;
@end

/* The bundle ID of the app whose mods these are, where that is not this one: the Transplant app of the Mac. */
void daisy_mods_of(NSString *bundle);
/* The UI edits a separate copy of the saved preferences from the running game. */
void daisy_mod_skip_once(void);
void daisy_mod_start(NSURL *root);
NSURL *daisy_mod_root(void);
BOOL daisy_unpack_mod(int fd, NSURL *freshDirectory, NSError **error);
NSDictionary *daisy_mod_package(NSURL *directory, NSError **error);
