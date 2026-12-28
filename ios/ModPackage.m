/* Package adapters produce data only. Neither importer interprets guest code. */
#import "Mods.h"
static NSString *owner;
void daisy_mods_of(NSString *bundle) { owner = bundle.copy; }

static NSDictionary *reject(NSError **error, NSString *why) {
    *error = [NSError errorWithDomain:@"DaisyMods" code:2 userInfo:@{NSLocalizedDescriptionKey:why}];
    return nil;
}
static NSData *metadata(NSURL *base, NSString *rel) {
    NSURL *url = [base URLByAppendingPathComponent:rel];
    NSNumber *size = nil;
    if (![url getResourceValue:&size forKey:NSURLFileSizeKey error:nil] || size.integerValue > 65536) return nil;
    return [NSData dataWithContentsOfURL:url];
}
static NSString *trim(NSString *s) {
    return [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}
static NSDictionary *lucas(NSURL *base, NSString *prefix, NSSet *names, NSMutableOrderedSet *issues) {
    NSMutableDictionary *info = [NSMutableDictionary dictionary];
    for (NSString *name in @[@"meta.ini", @"customfiles.ini"]) {
        NSString *ini = [prefix stringByAppendingString:name];
        if (![names containsObject:ini]) continue;
        NSData *data = metadata(base,ini);
        if (!data) return nil;
        NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]
                      ?: [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
        BOOL misc = YES;
        for (NSString *raw in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
            NSString *line = trim(raw);
            if (!line.length || [line hasPrefix:@";"] || [line hasPrefix:@"#"]) continue;
            NSString *lower = line.lowercaseString;
            if ([lower hasPrefix:@"["]) {
                if ([name isEqual:@"customfiles.ini"]) [issues addObject:@"CustomFiles.ini rules or handlers"];
                misc = [lower isEqual:@"[miscellaneous]"];
                if ([lower hasPrefix:@"[setting"]) [issues addObject:@"launcher settings"];
                continue;
            }
            if ([name isEqual:@"customfiles.ini"]) { [issues addObject:@"CustomFiles.ini rules or handlers"]; continue; }
            NSRange eq = [line rangeOfString:@"="];
            if (eq.location == NSNotFound) continue;
            NSString *key = trim([line substringToIndex:eq.location]).lowercaseString;
            NSString *value = trim([line substringFromIndex:NSMaxRange(eq)]);
            if ([key containsString:@"hack"] && ![value.lowercaseString isEqual:@"customfiles"])
                [issues addObject:[@"launcher hack " stringByAppendingString:value]];
            if ([key isEqual:@"requiredmod"]) [issues addObject:@"launcher dependencies"];
            if (misc && [@[@"title",@"version",@"description"] containsObject:key])
                info[[key isEqual:@"title"] ? @"name" : key] = value;
        }
    }
    return info;
}

NSDictionary *daisy_mod_package(NSURL *folder, NSError **error) {
    NSFileManager *manager = NSFileManager.defaultManager;
    NSArray *names = [manager subpathsOfDirectoryAtPath:folder.path error:error];
    if (!names) return nil;
    NSMutableSet *files = [NSMutableSet set];
    NSString *header = nil;
    for (NSString *rel in names) {
        BOOL dir;
        if (![manager fileExistsAtPath:[folder.path stringByAppendingPathComponent:rel] isDirectory:&dir] || dir ||
            [rel hasPrefix:@"__macosx/"] || [rel.lastPathComponent hasPrefix:@"."]) continue;
        NSString *path = rel.precomposedStringWithCanonicalMapping.lowercaseString;
        [files addObject:path];
        if ([@[@"manifest.json",@"meta.ini"] containsObject:path.lastPathComponent] && path.pathComponents.count <= 2) {
            if (header) return reject(error, @"Import one mod at a time.");
            header = path;
        }
    }
    if (!header) return reject(error, @"Use a ZIP with manifest.json and files/ or a Lucas mod with Meta.ini and CustomFiles/.");
    BOOL legacy = [header.lastPathComponent isEqual:@"meta.ini"];
    NSString *prefix = [header substringToIndex:header.length-header.lastPathComponent.length];
    NSString *assets = [prefix stringByAppendingString:legacy ? @"customfiles/" : @"files/"];
    NSMutableOrderedSet *issues = [NSMutableOrderedSet orderedSet];
    NSDictionary *info;
    if (legacy) info = lucas(folder,prefix,files,issues);
    else {
        NSData *json = metadata(folder,header);
        info = json ? [NSJSONSerialization JSONObjectWithData:json options:0 error:nil] : nil;
    }
    if (![info isKindOfClass:NSDictionary.class]) return reject(error, @"Invalid or oversized mod metadata.");
    for (NSString *field in @[@"name",@"version",@"description",@"bundleID"])
        if (info[field] && (![info[field] isKindOfClass:NSString.class] || [info[field] length] > 2048))
            return reject(error, @"Mod metadata must be short text.");
    if (!trim(info[@"name"]).length) return reject(error, @"A mod needs a name or Meta.ini Title.");
    if (info[@"bundleID"] && ![info[@"bundleID"] isEqual:owner ?: NSBundle.mainBundle.bundleIdentifier])
        [issues addObject:@"a different app is required"];
    NSMutableDictionary *map = [NSMutableDictionary dictionary];
    NSSet *native = [NSSet setWithArray:@[@"exe",@"dll",@"asi",@"dylib",@"so",@"sys",@"ocx",@"com",@"bat",@"cmd",@"lmlm",@"scr"]];
    for (NSString *path in files) {
        NSString *ext = path.pathExtension;
        if ([native containsObject:ext]) [issues addObject:@"native code, plugins or launcher packages"];
        if ([@[@"lua",@"luac"] containsObject:ext]) [issues addObject:@"Lua scripting"];
        if (legacy && [path hasPrefix:[prefix stringByAppendingString:@"additionalfiles/"]])
            [issues addObject:@"AdditionalFiles merging"];
        if (![path hasPrefix:assets]) continue;
        NSString *key = [path substringFromIndex:assets.length];
        if ([@[@"sav",@"save",@"dmp"] containsObject:ext]) [issues addObject:@"saved data"];
        map[key] = path;
    }
    if (!map.count) [issues addObject:@"no replacement files"];
    NSMutableDictionary *result = [@{@"name":trim(info[@"name"]), @"description":info[@"description"] ?: @"",
                                     @"version":info[@"version"] ?: @"", @"files":map} mutableCopy];
    if (issues.count) result[@"blocked"] = [@"Cannot enable — " stringByAppendingString:[issues.array componentsJoinedByString:@", "]];
    return result;
}
