/* An engine for test_engine_update.py: ios/Engine.m with a main that does what its arguments say, one after another. */
#import "../../ios/Engine.h"
#import "../../ios/GameSign.h"
int main(int argc, char **argv) {
    @autoreleasepool {
        printf("runs %s\n", daisy_engine_number().UTF8String);
        for (int i = 1; i < argc; i++) {
            NSString *a = @(argv[i]);
            NSError *e = nil;
            if ([a isEqual:@"about"]) printf("about %s\n", [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:daisy_engine_about() options:NSJSONWritingSortedKeys error:nil] encoding:NSUTF8StringEncoding].UTF8String);
            else if ([a isEqual:@"why"]) printf("why %s\n", daisy_engine_failure().UTF8String ?: "-");
            else if ([a isEqual:@"app"]) printf("app %s\n", daisy_sign_app().UTF8String ?: "-");
            else if ([a isEqual:@"check"]) daisy_engine_check();
            else if ([a isEqual:@"lives"]) daisy_engine_lives();
            else if ([a isEqual:@"has"]) printf("has %d\n", daisy_engine_has(@"abc"));
            else if ([a isEqual:@"dies"]) { fflush(stdout); _exit(9); }
            else if (daisy_engine_take([NSURL fileURLWithPath:a], @"abc", &e)) printf("took it, waits %d\n", daisy_engine_waits());
            else printf("refused: %s\n", e.localizedDescription.UTF8String);
        }
    }
    return 0;
}
