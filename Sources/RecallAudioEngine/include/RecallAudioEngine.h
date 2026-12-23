#import <AVFAudio/AVFAudio.h>

NS_ASSUME_NONNULL_BEGIN

@interface SafeAudioEngine : NSObject

- (instancetype)init NS_UNAVAILABLE;

+ (nullable AVAudioInputNode *)inputOf:(AVAudioEngine *)engine error:(NSError **)error;

+ (nullable AudioUnit)audioUnitOf:(AVAudioIONode *)node;

+ (nullable AVAudioFormat *)outputFormatOf:(AVAudioNode *)node error:(NSError **)error;

+ (nullable AVAudioFormat *)inputFormatOf:(AVAudioNode *)node error:(NSError **)error;

+ (BOOL)installTapOn:(AVAudioNode *)node
          bufferSize:(AVAudioFrameCount)bufferSize
              format:(AVAudioFormat *)format
               block:(AVAudioNodeTapBlock)block
               error:(NSError **)error;

+ (BOOL)start:(AVAudioEngine *)engine error:(NSError **)error;

+ (void)stop:(AVAudioEngine *)engine;

@end

NS_ASSUME_NONNULL_END
