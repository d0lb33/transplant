/* A game's preferences. On a Mac every app has a file of its own in the user's Library, but here the game is a guest in
 * Transplant and would read and write Transplant's. So each name has its file in the game's own folder, as on a Mac, where a
 * backup of its saves finds it. iOS's own code goes on with the real ones. */
#import "Kit.h"
#import <objc/runtime.h>

@interface KitStore : NSObject
@property(nonatomic, readonly) NSMutableDictionary *values;
@end
@implementation KitStore { NSURL *_file; BOOL _changed; }
static NSMutableDictionary<NSString *, KitStore *> *stores;
+ (KitStore *)of:(NSString *)name {
    NSString *own = [NSBundle bundleWithURL:kit_app].bundleIdentifier ?: @"game";
    if (!name.length || [name isEqual:(__bridge NSString *)kCFPreferencesCurrentApplication]) name = own;
    if ([name isEqual:(__bridge NSString *)kCFPreferencesAnyApplication] || [name isEqual:NSGlobalDomain]) name = @".GlobalPreferences";
    name = [name stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
    @synchronized (KitStore.class) {
        if (!stores) stores = [NSMutableDictionary new];
        KitStore *s = stores[name];
        if (!s) { s = [KitStore new]; [s read:[kit_data URLByAppendingPathComponent:[NSString stringWithFormat:@"Library/Preferences/%@.plist", name]]]; stores[name] = s; }
        return s;
    }
}
- (void)read:(NSURL *)file {
    _file = file;
    NSData *d = [NSData dataWithContentsOfURL:file];
    id was = d ? [NSPropertyListSerialization propertyListWithData:d options:0 format:NULL error:nil] : nil;
    if (d && ![was isKindOfClass:NSDictionary.class]) SAY(@"the game's preferences could not be read: %@", file.lastPathComponent);
    _values = [was isKindOfClass:NSDictionary.class] ? [was mutableCopy] : [NSMutableDictionary new];
}
- (id)get:(NSString *)key { @synchronized (self) { return key ? _values[key] : nil; } }
- (NSDictionary *)all { @synchronized (self) { return [_values copy]; } }
- (void)set:(id)value key:(NSString *)key {
    if (!key) return;
    if (value && ![NSPropertyListSerialization propertyList:value isValidForFormat:NSPropertyListBinaryFormat_v1_0]) { SAY(@"a preference of the game has a kind that no file can hold: %@", key); return; }
    @synchronized (self) {
        if (value == _values[key] || [value isEqual:_values[key]]) return;
        _values[key] = [value conformsToProtocol:@protocol(NSCopying)] ? [value copy] : value;
        if (_changed) return;
        _changed = YES;                             // many changes at once are one write
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ [self write]; });
}
- (BOOL)write {
    @synchronized (self) {
        if (!_changed) return YES;
        NSError *e = nil;
        NSData *d = [NSPropertyListSerialization dataWithPropertyList:_values format:NSPropertyListBinaryFormat_v1_0 options:0 error:&e];
        if (![d writeToURL:_file options:NSDataWritingAtomic error:&e]) { SAY(@"the game's preferences were not saved: %@", e.localizedDescription); return NO; }
        _changed = NO;
        return YES;
    }
}
@end
void kit_keep_prefs(void) { NSArray *all; @synchronized (KitStore.class) { all = stores.allValues; } for (KitStore *s in all) [s write]; }

// ---- NSUserDefaults ------------------------------------------------------------------------------------------------

@interface KitDefaults : NSUserDefaults
@end
@implementation KitDefaults { KitStore *_store; NSMutableDictionary *_usual; }
static KitDefaults *made(NSString *name) { KitDefaults *d = [[KitDefaults alloc] initWithSuiteName:nil]; d->_store = [KitStore of:name]; d->_usual = [NSMutableDictionary new]; return d; }
+ (NSUserDefaults *)main { static KitDefaults *d; static dispatch_once_t once; dispatch_once(&once, ^{ d = made(nil); }); return d; }
- (id)objectForKey:(NSString *)k { id v = [_store get:k]; if (v || !k) return v; @synchronized (_usual) { return _usual[k]; } }
- (id)valueForKey:(NSString *)k { return [self objectForKey:k]; }
- (void)tell { [NSNotificationCenter.defaultCenter postNotificationName:NSUserDefaultsDidChangeNotification object:self]; }
- (void)setObject:(id)v forKey:(NSString *)k { [self willChangeValueForKey:k]; [_store set:v key:k]; [self didChangeValueForKey:k]; [self tell]; }
- (void)setValue:(id)v forKey:(NSString *)k { [self setObject:v forKey:k]; }
- (void)removeObjectForKey:(NSString *)k { [self setObject:nil forKey:k]; }
- (void)registerDefaults:(NSDictionary *)d { @synchronized (_usual) { [_usual addEntriesFromDictionary:d]; } }
- (NSDictionary *)dictionaryRepresentation { NSMutableDictionary *d; @synchronized (_usual) { d = [_usual mutableCopy]; } [d addEntriesFromDictionary:[_store all]]; return d; }
- (BOOL)synchronize { return [_store write]; }
- (NSString *)stringForKey:(NSString *)k { id v = [self objectForKey:k]; return [v isKindOfClass:NSString.class] ? v : [v isKindOfClass:NSNumber.class] ? [v stringValue] : nil; }
- (NSArray *)arrayForKey:(NSString *)k { id v = [self objectForKey:k]; return [v isKindOfClass:NSArray.class] ? v : nil; }
- (NSArray *)stringArrayForKey:(NSString *)k { NSArray *v = [self arrayForKey:k]; for (id s in v) if (![s isKindOfClass:NSString.class]) return nil; return v; }
- (NSDictionary *)dictionaryForKey:(NSString *)k { id v = [self objectForKey:k]; return [v isKindOfClass:NSDictionary.class] ? v : nil; }
- (NSData *)dataForKey:(NSString *)k { id v = [self objectForKey:k]; return [v isKindOfClass:NSData.class] ? v : nil; }
- (NSInteger)integerForKey:(NSString *)k { id v = [self objectForKey:k]; return [v respondsToSelector:@selector(integerValue)] ? [v integerValue] : 0; }
- (float)floatForKey:(NSString *)k { id v = [self objectForKey:k]; return [v respondsToSelector:@selector(floatValue)] ? [v floatValue] : 0; }
- (double)doubleForKey:(NSString *)k { id v = [self objectForKey:k]; return [v respondsToSelector:@selector(doubleValue)] ? [v doubleValue] : 0; }
- (BOOL)boolForKey:(NSString *)k { id v = [self objectForKey:k]; return [v respondsToSelector:@selector(boolValue)] ? [v boolValue] : NO; }
- (NSURL *)URLForKey:(NSString *)k {
    id v = [self objectForKey:k];
    if ([v isKindOfClass:NSString.class]) return [NSURL fileURLWithPath:[v stringByExpandingTildeInPath]];
    return [v isKindOfClass:NSData.class] ? [NSKeyedUnarchiver unarchivedObjectOfClass:NSURL.class fromData:v error:nil] : nil;
}
- (void)setInteger:(NSInteger)v forKey:(NSString *)k { [self setObject:@(v) forKey:k]; }
- (void)setFloat:(float)v forKey:(NSString *)k { [self setObject:@(v) forKey:k]; }
- (void)setDouble:(double)v forKey:(NSString *)k { [self setObject:@(v) forKey:k]; }
- (void)setBool:(BOOL)v forKey:(NSString *)k { [self setObject:@(v) forKey:k]; }
- (void)setURL:(NSURL *)v forKey:(NSString *)k { [self setObject:v.isFileURL ? v.path : v ? [NSKeyedArchiver archivedDataWithRootObject:v requiringSecureCoding:YES error:nil] : nil forKey:k]; }
- (NSDictionary *)persistentDomainForName:(NSString *)n { return [[KitStore of:n] all]; }
- (void)setPersistentDomain:(NSDictionary *)d forName:(NSString *)n { KitStore *s = [KitStore of:n]; for (NSString *k in [s all]) if (!d[k]) [s set:nil key:k]; for (NSString *k in d) [s set:d[k] key:k]; }
- (void)removePersistentDomainForName:(NSString *)n { [self setPersistentDomain:@{} forName:n]; }
@end
static IMP mainWas, suiteWas;
static id standard(id me, SEL s) { return kit_from_game(__builtin_return_address(0)) ? [KitDefaults main] : ((id (*)(id, SEL))mainWas)(me, s); }
typedef id (*Suite)(id __attribute__((ns_consumed)), SEL, NSString *) __attribute__((ns_returns_retained));
static __attribute__((ns_returns_retained)) id suite(id __attribute__((ns_consumed)) me, SEL s, NSString *name) {
    if (kit_from_game(__builtin_return_address(0)) && [me class] == NSUserDefaults.class) return made(name);
    return ((Suite)suiteWas)(me, s, name);
}
void kit_prefs(void) {
    mainWas = method_setImplementation(class_getClassMethod(NSUserDefaults.class, @selector(standardUserDefaults)), (IMP)standard);
    suiteWas = method_setImplementation(class_getInstanceMethod(NSUserDefaults.class, @selector(initWithSuiteName:)), (IMP)suite);
}

// ---- CFPreferences, which some engines use directly ----------------------------------------------------------------

#define STORE(app) [KitStore of:(__bridge NSString *)(app)]
#define KEY(k) ((__bridge NSString *)(k))
CFPropertyListRef kit_pget(CFStringRef k, CFStringRef app) __asm("_CFPreferencesCopyAppValue");
CFPropertyListRef kit_pget(CFStringRef k, CFStringRef app) { return CFBridgingRetain([STORE(app) get:KEY(k)]); }
void kit_pset(CFStringRef k, CFPropertyListRef v, CFStringRef app) __asm("_CFPreferencesSetAppValue");
void kit_pset(CFStringRef k, CFPropertyListRef v, CFStringRef app) { [STORE(app) set:(__bridge id)v key:KEY(k)]; }
Boolean kit_pbool(CFStringRef k, CFStringRef app, Boolean *ok) __asm("_CFPreferencesGetAppBooleanValue");
Boolean kit_pbool(CFStringRef k, CFStringRef app, Boolean *ok) { id v = [STORE(app) get:KEY(k)]; BOOL is = [v respondsToSelector:@selector(boolValue)]; if (ok) *ok = is; return is && [v boolValue]; }
CFIndex kit_pint(CFStringRef k, CFStringRef app, Boolean *ok) __asm("_CFPreferencesGetAppIntegerValue");
CFIndex kit_pint(CFStringRef k, CFStringRef app, Boolean *ok) { id v = [STORE(app) get:KEY(k)]; BOOL is = [v respondsToSelector:@selector(integerValue)]; if (ok) *ok = is; return is ? [v integerValue] : 0; }
Boolean kit_psync(CFStringRef app) __asm("_CFPreferencesAppSynchronize");
Boolean kit_psync(CFStringRef app) { return [STORE(app) write]; }
CFPropertyListRef kit_pget2(CFStringRef k, CFStringRef app, CFStringRef user, CFStringRef host) __asm("_CFPreferencesCopyValue");
CFPropertyListRef kit_pget2(CFStringRef k, CFStringRef app, CFStringRef user, CFStringRef host) { return kit_pget(k, app); }
void kit_pset2(CFStringRef k, CFPropertyListRef v, CFStringRef app, CFStringRef user, CFStringRef host) __asm("_CFPreferencesSetValue");
void kit_pset2(CFStringRef k, CFPropertyListRef v, CFStringRef app, CFStringRef user, CFStringRef host) { kit_pset(k, v, app); }
Boolean kit_psync2(CFStringRef app, CFStringRef user, CFStringRef host) __asm("_CFPreferencesSynchronize");
Boolean kit_psync2(CFStringRef app, CFStringRef user, CFStringRef host) { return kit_psync(app); }
CFArrayRef kit_pkeys(CFStringRef app, CFStringRef user, CFStringRef host) __asm("_CFPreferencesCopyKeyList");
CFArrayRef kit_pkeys(CFStringRef app, CFStringRef user, CFStringRef host) { NSArray *k = [STORE(app) all].allKeys; return k.count ? (CFArrayRef)CFBridgingRetain(k) : NULL; }
CFDictionaryRef kit_pmany(CFArrayRef keys, CFStringRef app, CFStringRef user, CFStringRef host) __asm("_CFPreferencesCopyMultiple");
CFDictionaryRef kit_pmany(CFArrayRef keys, CFStringRef app, CFStringRef user, CFStringRef host) {
    NSDictionary *all = [STORE(app) all];
    return (CFDictionaryRef)CFBridgingRetain(keys ? [all dictionaryWithValuesForKeys:[(__bridge NSArray *)keys filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(id k, id b) { return all[k] != nil; }]]] : all);
}
void kit_pmanyset(CFDictionaryRef set, CFArrayRef gone, CFStringRef app, CFStringRef user, CFStringRef host) __asm("_CFPreferencesSetMultiple");
void kit_pmanyset(CFDictionaryRef set, CFArrayRef gone, CFStringRef app, CFStringRef user, CFStringRef host) {
    [(__bridge NSDictionary *)set enumerateKeysAndObjectsUsingBlock:^(id k, id v, BOOL *stop) { [STORE(app) set:v key:k]; }];
    for (NSString *k in (__bridge NSArray *)gone) [STORE(app) set:nil key:k];
}
