/* The program of the Transplant app for iPhone and iPad. Everything else is in its engine, a library that Transplant can replace
 * by itself (ios/Engine.h), so this file should hardly ever change: a change here needs a new IPA.
 *
 * It opens the engine that came last, or the one in the app when that one is newer, does not load, or has not lived through its
 * last two starts. The engine is told why, and says it to the person. tools/build_library.py puts the two together. */
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <unistd.h>

enum { TRIES = 2 };

int main(int argc, char **argv) {
    int (*start)(int, char **, const char *) = NULL;
    static char why[1000];
    @autoreleasepool {
        NSBundle *app = NSBundle.mainBundle;
        NSURL *support = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
        NSURL *folder = [support URLByAppendingPathComponent:@"Engine/Now" isDirectory:YES], *update = [folder URLByAppendingPathComponent:@"engine.dylib"];
        void *image = NULL;
        if (access(update.fileSystemRepresentation, R_OK) == 0) {
            NSDictionary *its = [NSDictionary dictionaryWithContentsOfURL:[folder URLByAppendingPathComponent:@"Info.plist"] error:nil];
            NSURL *tries = [folder URLByAppendingPathComponent:@"Tries"];
            id made = its[@"TransplantMade"], needs = its[@"TransplantStarter"];
            int before = [[NSString stringWithContentsOfURL:tries encoding:NSUTF8StringEncoding error:nil] intValue];
            if (![made isKindOfClass:NSNumber.class] || ![needs isKindOfClass:NSNumber.class]) strlcpy(why, "It is damaged", sizeof why);
            else if ([made longLongValue] <= [[app objectForInfoDictionaryKey:@"TransplantMade"] longLongValue]) { }      // the app was installed after it
            else if ([needs intValue] > [[app objectForInfoDictionaryKey:@"TransplantStarter"] intValue]) strlcpy(why, "It needs a newer Transplant app", sizeof why);
            else if (before >= TRIES) strlcpy(why, "It closed each time it started", sizeof why);
            else {
                [[NSString stringWithFormat:@"%d", before + 1] writeToURL:tries atomically:YES encoding:NSUTF8StringEncoding error:nil];       // the engine removes it
                image = dlopen(update.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
                if (image) start = (int (*)(int, char **, const char *))dlsym(image, "transplant_engine_start");
                if (!start) { strlcpy(why, dlerror() ?: "It could not be opened", sizeof why); [NSFileManager.defaultManager removeItemAtURL:tries error:nil]; }
            }
        }
        if (!start) {
            image = dlopen([app.privateFrameworksPath stringByAppendingPathComponent:@"engine.dylib"].fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
            if (image) start = (int (*)(int, char **, const char *))dlsym(image, "transplant_engine_start");
            if (!start) { fprintf(stderr, "Transplant: %s\n", dlerror() ?: "no engine"); return 1; }
        }
    }
    return start(argc, argv, why[0] ? why : NULL);
}
