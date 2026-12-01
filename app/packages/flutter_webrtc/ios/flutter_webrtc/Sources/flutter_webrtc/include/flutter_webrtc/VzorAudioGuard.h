#import <Foundation/Foundation.h>

/// Vzor: while on, other code (the video player) can't switch the audio session away from the
/// call's PlayAndRecord / VideoChat setup or deactivate it. Off: everything passes as usual.
void vzor_audio_guard_set(BOOL on);
