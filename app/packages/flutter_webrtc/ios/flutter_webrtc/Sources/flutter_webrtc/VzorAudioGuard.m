// Vzor: keeps the iPhone's audio set up for the call while voice is on.
//
// The video player (mpv's audiounit output) switches the shared audio session to Playback /
// MoviePlayback every time its sound starts, and may deactivate it when it stops. That takes the
// microphone and the call's sound away from WebRTC: nothing is sent and friends play as silence.
// While the guard is on, such calls are answered "done" without touching the session; the film
// keeps playing through the call's PlayAndRecord session, which can play anything.
#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>

#import "VzorAudioGuard.h"

static volatile BOOL guardOn = NO;

static BOOL callCategory(NSString* category) {
  return [category isEqualToString:AVAudioSessionCategoryPlayAndRecord] ||
         [category isEqualToString:AVAudioSessionCategoryRecord];
}

static BOOL callMode(NSString* mode) {
  return [mode isEqualToString:AVAudioSessionModeVoiceChat] ||
         [mode isEqualToString:AVAudioSessionModeVideoChat];
}

@implementation AVAudioSession (VzorAudioGuard)

- (BOOL)vzor_setCategory:(NSString*)category error:(NSError**)error {
  if (guardOn && !callCategory(category)) {
    if (error) *error = nil;
    return YES;
  }
  return [self vzor_setCategory:category error:error];
}

- (BOOL)vzor_setCategory:(NSString*)category
             withOptions:(AVAudioSessionCategoryOptions)options
                   error:(NSError**)error {
  if (guardOn && !callCategory(category)) {
    if (error) *error = nil;
    return YES;
  }
  return [self vzor_setCategory:category withOptions:options error:error];
}

- (BOOL)vzor_setCategory:(NSString*)category
                    mode:(NSString*)mode
                 options:(AVAudioSessionCategoryOptions)options
                   error:(NSError**)error {
  if (guardOn && !callCategory(category)) {
    if (error) *error = nil;
    return YES;
  }
  return [self vzor_setCategory:category mode:mode options:options error:error];
}

- (BOOL)vzor_setMode:(NSString*)mode error:(NSError**)error {
  if (guardOn && !callMode(mode)) {
    if (error) *error = nil;
    return YES;
  }
  return [self vzor_setMode:mode error:error];
}

- (BOOL)vzor_setActive:(BOOL)active error:(NSError**)error {
  if (guardOn && !active) {
    if (error) *error = nil;
    return YES;
  }
  return [self vzor_setActive:active error:error];
}

- (BOOL)vzor_setActive:(BOOL)active
           withOptions:(AVAudioSessionSetActiveOptions)options
                 error:(NSError**)error {
  if (guardOn && !active) {
    if (error) *error = nil;
    return YES;
  }
  return [self vzor_setActive:active withOptions:options error:error];
}

@end

static void vzor_swap(SEL original, SEL replacement) {
  Class c = [AVAudioSession class];
  Method a = class_getInstanceMethod(c, original);
  Method b = class_getInstanceMethod(c, replacement);
  if (a && b) method_exchangeImplementations(a, b);
}

void vzor_audio_guard_set(BOOL on) {
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    vzor_swap(@selector(setCategory:error:), @selector(vzor_setCategory:error:));
    vzor_swap(@selector(setCategory:withOptions:error:), @selector(vzor_setCategory:withOptions:error:));
    vzor_swap(@selector(setCategory:mode:options:error:), @selector(vzor_setCategory:mode:options:error:));
    vzor_swap(@selector(setMode:error:), @selector(vzor_setMode:error:));
    vzor_swap(@selector(setActive:error:), @selector(vzor_setActive:error:));
    vzor_swap(@selector(setActive:withOptions:error:), @selector(vzor_setActive:withOptions:error:));
  });
  guardOn = on;
}
