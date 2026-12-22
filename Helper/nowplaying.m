// Loaded into /usr/bin/perl by nowplaying.pl. Since macOS 15.4 only Apple-signed processes may
// read now-playing info. Prints one JSON object per line whenever something changes.
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <unistd.h>

typedef void (*InfoFn)(dispatch_queue_t, void (^)(CFDictionaryRef));
typedef void (*PlayingFn)(dispatch_queue_t, void (^)(Boolean));
typedef void (*ClientFn)(dispatch_queue_t, void (^)(id));
typedef void (*RegisterFn)(dispatch_queue_t);

static InfoFn getInfo;
static PlayingFn getPlaying;
static ClientFn getClient;
static NSString *lastArt;
static NSData *lastLine;
static BOOL pending;

static void emit(NSDictionary *info, BOOL playing, NSString *bundle) {
    id (^get)(NSString *) = ^id(NSString *k) {
        return info[[@"kMRMediaRemoteNowPlayingInfo" stringByAppendingString:k]];
    };
    NSMutableDictionary *o = [NSMutableDictionary dictionary];
    NSString *title = get(@"Title");
    o[@"active"] = title.length ? @YES : @NO;
    NSString *artKey = nil, *art = nil;
    if (title.length) {
        NSString *artist = get(@"Artist") ?: @"", *album = get(@"Album") ?: @"";
        NSDate *stamp = get(@"Timestamp");
        o[@"title"] = title;
        o[@"artist"] = artist;
        o[@"track"] = [@[title, artist, album] componentsJoinedByString:@"|"];
        double duration = [get(@"Duration") doubleValue], elapsed = [get(@"ElapsedTime") doubleValue];
        o[@"duration"] = @(isfinite(duration) ? duration : 0);
        o[@"elapsed"] = @(isfinite(elapsed) ? elapsed : 0);
        o[@"timestamp"] = @(stamp ? stamp.timeIntervalSince1970 : 0);
        o[@"playing"] = playing ? @YES : @NO;
        o[@"bundle"] = bundle ?: @"";
        NSData *d = get(@"ArtworkData");
        if (d.length) {
            artKey = [NSString stringWithFormat:@"%@%@%lu", bundle, o[@"track"], (unsigned long)d.length];
            if (![artKey isEqual:lastArt]) art = [d base64EncodedStringWithOptions:0];
        }
    }
    lastArt = artKey;
    NSData *line = [NSJSONSerialization dataWithJSONObject:o options:NSJSONWritingSortedKeys error:nil];
    if (!line || (!art && [line isEqual:lastLine])) return;
    lastLine = line;
    if (art) {
        o[@"artwork"] = art;
        line = [NSJSONSerialization dataWithJSONObject:o options:0 error:nil];
    }
    fwrite(line.bytes, 1, line.length, stdout);
    fputc('\n', stdout);
    fflush(stdout);
}

static void refresh(void) {
    if (pending) return;   // changes arrive in bursts
    pending = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        pending = NO;
        getInfo(dispatch_get_main_queue(), ^(CFDictionaryRef raw) {
            NSDictionary *info = [(__bridge NSDictionary *)raw copy];
            getPlaying(dispatch_get_main_queue(), ^(Boolean playing) {
                getClient(dispatch_get_main_queue(), ^(id client) {
                    NSString *bundle = nil;
                    for (NSString *k in @[@"parentApplicationBundleIdentifier", @"bundleIdentifier"])
                        if (!bundle.length && [client respondsToSelector:NSSelectorFromString(k)]) bundle = [client valueForKey:k];
                    emit(info, playing, bundle);
                });
            });
        });
    });
}

__attribute__((visibility("default"))) void perch_run(void) {
    void *l = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
    if (!l) exit(1);
    getInfo = (InfoFn)dlsym(l, "MRMediaRemoteGetNowPlayingInfo");
    getPlaying = (PlayingFn)dlsym(l, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
    getClient = (ClientFn)dlsym(l, "MRMediaRemoteGetNowPlayingClient");
    RegisterFn reg = (RegisterFn)dlsym(l, "MRMediaRemoteRegisterForNowPlayingNotifications");
    if (!getInfo || !getPlaying || !getClient || !reg) exit(1);

    // Quit with the app, even if it crashes.
    static dispatch_source_t parent;
    parent = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, getppid(), DISPATCH_PROC_EXIT, dispatch_get_main_queue());
    dispatch_source_set_event_handler(parent, ^{ exit(0); });
    dispatch_resume(parent);

    reg(dispatch_get_main_queue());
    for (NSString *n in @[@"kMRMediaRemoteNowPlayingInfoDidChangeNotification",
                          @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
                          @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification"])
        [NSNotificationCenter.defaultCenter addObserverForName:n object:nil queue:NSOperationQueue.mainQueue
                                                    usingBlock:^(NSNotification *_) { refresh(); }];
    refresh();
    CFRunLoopRun();
}
