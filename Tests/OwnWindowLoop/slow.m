#import <Foundation/Foundation.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#import <objc/runtime.h>

typedef void (^Answer)(NSError *);
typedef void (*Original)(id, SEL, id, Answer);

static Original original;
static dispatch_queue_t line;
static NSString *folder;
static NSString *lastMode;
static uint64_t state;

static double nextRandom(void) {
    state = state * 6364136223846793005ULL + 1442695040888963407ULL;
    return (double)(state >> 33) / (double)(1ULL << 31);
}

static void note(NSDictionary *row) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:row options:0 error:nil];
    NSString *path = [folder stringByAppendingPathComponent:@"filter-log.jsonl"];
    NSFileHandle *file = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!file) {
        [[NSFileManager defaultManager] createFileAtPath:path contents:nil attributes:nil];
        file = [NSFileHandle fileHandleForWritingAtPath:path];
    }
    [file seekToEndOfFile];
    [file writeData:data];
    [file writeData:[@"\n" dataUsingEncoding:NSUTF8StringEncoding]];
    [file closeFile];
}

static double choose(BOOL *early) {
    NSString *text = [NSString stringWithContentsOfFile:[folder stringByAppendingPathComponent:@"filter-mode"]
                                               encoding:NSUTF8StringEncoding
                                                  error:nil] ?: @"0 late";
    if (![text isEqualToString:lastMode]) {
        lastMode = text;
        state = 20261222;
    }
    NSArray<NSString *> *parts = [text componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    *early = parts.count > 1 && [parts[1] isEqualToString:@"early"];
    if ([parts[0] isEqualToString:@"mix"]) {
        double pick = nextRandom();
        double length = nextRandom();
        return pick < 1.0 / 15.0 ? 14 : 3 + 3 * length;
    }
    return parts[0].doubleValue;
}

static void slowUpdate(id stream, SEL name, id filter, Answer handler) {
    Answer kept = [handler copy];
    double asked = NSDate.date.timeIntervalSince1970;
    dispatch_async(line, ^{
        BOOL early = NO;
        double seconds = choose(&early);
        double before = early || seconds <= 0 ? 0 : MAX(0, seconds - 0.3);
        dispatch_queue_t queue = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(before * NSEC_PER_SEC)), queue, ^{
            double sent = NSDate.date.timeIntervalSince1970;
            original(stream, name, filter, ^(NSError *error) {
                double real = NSDate.date.timeIntervalSince1970 - sent;
                double left = MAX(0, seconds - (NSDate.date.timeIntervalSince1970 - asked));
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(left * NSEC_PER_SEC)), queue, ^{
                    double done = NSDate.date.timeIntervalSince1970;
                    dispatch_async(line, ^{
                        note(@{@"asked": @(asked), @"done": @(done), @"wanted": @(seconds), @"macos": @(real),
                               @"early": @(early), @"failed": @(error != nil)});
                    });
                    if (kept) kept(error);
                });
            });
        });
    });
}

__attribute__((constructor)) static void install(void) {
    @autoreleasepool {
        NSDictionary *environment = NSProcessInfo.processInfo.environment;
        folder = environment[@"OWN_WINDOW_LOOP_FOLDER"];
        if (![environment[@"RECALL_CLOUD_JOB"] isEqualToString:@"1"] || !folder) return;
        line = dispatch_queue_create("slow-filter", DISPATCH_QUEUE_SERIAL);
        Method method = class_getInstanceMethod(SCStream.class, @selector(updateContentFilter:completionHandler:));
        if (!method) return;
        original = (Original)method_getImplementation(method);
        method_setImplementation(method, (IMP)slowUpdate);
        note(@{@"installed": @(NSDate.date.timeIntervalSince1970), @"pid": @(getpid())});
    }
}
