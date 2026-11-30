#import <Foundation/Foundation.h>
#import "AudioProcessingAdapter.h"

/// Vzor: RNNoise on the microphone (capture post-processing), plus speech detection.
@interface VzorDenoise : NSObject <ExternalAudioProcessingDelegate>
@end
