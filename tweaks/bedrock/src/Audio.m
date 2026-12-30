// Audio: how Minecraft's sound lives with music and podcasts. AGPL-3.0.
// "audioMode": "mix" (default) plays over other audio, "duck" lowers it while you play, "solo" stops
// it, "game" leaves Minecraft's own choice. "duck" uses the playback category, which also plays with
// the silent switch on.
#import <AVFoundation/AVFoundation.h>
#import "BTCommon.h"

typedef NS_ENUM(NSInteger, BTTAudioMode) { BTTAudioMix, BTTAudioDuck, BTTAudioSolo };
static BTTAudioMode audioMode;
static __thread BOOL inside; // already in one of the replacements on this thread
static const AVAudioSessionCategoryOptions sharingOptions =
    AVAudioSessionCategoryOptionMixWithOthers | AVAudioSessionCategoryOptionDuckOthers
    | (AVAudioSessionCategoryOptions)0x10 /* InterruptSpokenAudioAndMixWithOthers */;

static void adjust(NSString *__strong *category, AVAudioSessionCategoryOptions *options) {
    NSString *name = *category;
    BOOL ambient = [name isEqualToString:AVAudioSessionCategoryAmbient] || [name isEqualToString:AVAudioSessionCategorySoloAmbient];
    if (ambient) {
        if (audioMode == BTTAudioDuck) name = AVAudioSessionCategoryPlayback;
        else name = audioMode == BTTAudioMix ? AVAudioSessionCategoryAmbient : AVAudioSessionCategorySoloAmbient;
    }
    if ([name isEqualToString:AVAudioSessionCategoryPlayback] || [name isEqualToString:AVAudioSessionCategoryPlayAndRecord]
        || [name isEqualToString:AVAudioSessionCategoryMultiRoute]) {
        *options &= ~sharingOptions;
        if (audioMode != BTTAudioSolo) *options |= AVAudioSessionCategoryOptionMixWithOthers;
        if (audioMode == BTTAudioDuck) *options |= AVAudioSessionCategoryOptionDuckOthers;
    } else if ([name isEqualToString:AVAudioSessionCategoryAmbient] || [name isEqualToString:AVAudioSessionCategorySoloAmbient]) {
        *options &= ~sharingOptions; // these two take no sharing options
    }
    *category = name;
}

void BTTInstallAudio(void) {
    NSString *mode = BTTString(@"audioMode", @"mix");
    if (!BTTBool(@"audio", YES) || [mode isEqualToString:@"game"] || !BTTClaim("audio")) return;
    audioMode = [mode isEqualToString:@"duck"] ? BTTAudioDuck : [mode isEqualToString:@"solo"] ? BTTAudioSolo : BTTAudioMix;

    AVAudioSession *session = AVAudioSession.sharedInstance;
    Class cls = object_getClass(session);
    SEL plain = @selector(setCategory:error:);
    SEL withOptions = @selector(setCategory:withOptions:error:);
    SEL withMode = @selector(setCategory:mode:options:error:);
    SEL withPolicy = @selector(setCategory:mode:routeSharingPolicy:options:error:);
    static IMP origPlain, origOptions; // the plain one also calls the one with options
    typedef BOOL (*Options)(id, SEL, NSString *, AVAudioSessionCategoryOptions, NSError **);
    typedef BOOL (*Mode)(id, SEL, NSString *, NSString *, AVAudioSessionCategoryOptions, NSError **);
    typedef BOOL (*Policy)(id, SEL, NSString *, NSString *, NSUInteger, AVAudioSessionCategoryOptions, NSError **);

    // Each replacement falls back to exactly what the game asked for if iOS refuses the change. The
    // originals call each other (withOptions: goes through setCategory:error:), so a call made while one
    // of these is already running passes straight through: without that they'd recurse forever.
    BTTHook(cls, withOptions, ^id(IMP original) {
        origOptions = original;
        return ^BOOL(id me, NSString *category, AVAudioSessionCategoryOptions options, NSError **error) {
            if (inside) return ((Options)origOptions)(me, withOptions, category, options, error);
            inside = YES;
            NSString *wanted = category;
            AVAudioSessionCategoryOptions wantedOptions = options;
            adjust(&wanted, &wantedOptions);
            BOOL done = ((Options)origOptions)(me, withOptions, wanted, wantedOptions, error)
                || ((Options)origOptions)(me, withOptions, category, options, error);
            inside = NO;
            return done;
        };
    });
    BTTHook(cls, plain, ^id(IMP original) {
        origPlain = original;
        return ^BOOL(id me, NSString *category, NSError **error) {
            typedef BOOL (*Plain)(id, SEL, NSString *, NSError **);
            if (inside) return ((Plain)origPlain)(me, plain, category, error);
            inside = YES;
            NSString *wanted = category;
            AVAudioSessionCategoryOptions options = 0;
            adjust(&wanted, &options);
            BOOL done = options ? ((Options)origOptions)(me, withOptions, wanted, options, error)
                                : ((Plain)origPlain)(me, plain, wanted, error);
            if (!done) done = ((Plain)origPlain)(me, plain, category, error);
            inside = NO;
            return done;
        };
    });
    BTTHook(cls, withMode, ^id(IMP origMode) {
        return ^BOOL(id me, NSString *category, NSString *m, AVAudioSessionCategoryOptions options, NSError **error) {
            if (inside) return ((Mode)origMode)(me, withMode, category, m, options, error);
            inside = YES;
            NSString *wanted = category;
            AVAudioSessionCategoryOptions wantedOptions = options;
            adjust(&wanted, &wantedOptions);
            BOOL done = ((Mode)origMode)(me, withMode, wanted, m, wantedOptions, error)
                || ((Mode)origMode)(me, withMode, category, m, options, error);
            inside = NO;
            return done;
        };
    });
    BTTHook(cls, withPolicy, ^id(IMP origPolicy) {
        return ^BOOL(id me, NSString *category, NSString *m, NSUInteger policy,
                                                       AVAudioSessionCategoryOptions options, NSError **error) {
            if (inside) return ((Policy)origPolicy)(me, withPolicy, category, m, policy, options, error);
            inside = YES;
            NSString *wanted = category;
            AVAudioSessionCategoryOptions wantedOptions = options;
            if (policy == 0) adjust(&wanted, &wantedOptions); // long-form routes can't be shared
            BOOL done = ((Policy)origPolicy)(me, withPolicy, wanted, m, policy, wantedOptions, error)
                || ((Policy)origPolicy)(me, withPolicy, category, m, policy, options, error);
            inside = NO;
            return done;
        };
    });

    // Also apply to the current category, in case the game never sets one (the default stops music).
    void (^applyNow)(void) = ^{
        NSString *category = session.category;
        AVAudioSessionCategoryOptions options = session.categoryOptions;
        adjust(&category, &options);
        if ([category isEqualToString:session.category] && options == session.categoryOptions) return;
        NSError *error = nil;
        BTTLog(@"Audio: changing %@ to %@", session.category, category);
        if (![session setCategory:category withOptions:options error:&error]) BTTLog(@"Audio: %@", error.localizedDescription);
    };
    applyNow();
    BTTWhenActive(applyNow);
    BTTLog(@"Audio: on (%@)", mode);
}
