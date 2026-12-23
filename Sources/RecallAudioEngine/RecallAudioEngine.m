#import "RecallAudioEngine.h"

static NSError *RecallAudioRefusal(NSException *exception) {
    return [NSError errorWithDomain:@"RecallAudioEngine"
                               code:1
                           userInfo:@{
                               NSLocalizedDescriptionKey: exception.reason ?: exception.name
                           }];
}

static NSError *RecallAudioNothing(void) {
    return [NSError errorWithDomain:@"RecallAudioEngine"
                               code:2
                           userInfo:@{NSLocalizedDescriptionKey: @"macOS gave no audio input"}];
}

@implementation SafeAudioEngine

+ (AVAudioInputNode *)inputOf:(AVAudioEngine *)engine error:(NSError **)error {
    @try {
        AVAudioInputNode *input = engine.inputNode;
        if (!input && error) *error = RecallAudioNothing();
        return input;
    } @catch (NSException *exception) {
        if (error) *error = RecallAudioRefusal(exception);
        return nil;
    }
}

+ (AudioUnit)audioUnitOf:(AVAudioIONode *)node {
    @try {
        return node.audioUnit;
    } @catch (NSException *exception) {
        return NULL;
    }
}

+ (AVAudioFormat *)outputFormatOf:(AVAudioNode *)node error:(NSError **)error {
    @try {
        AVAudioFormat *format = [node outputFormatForBus:0];
        if (!format && error) *error = RecallAudioNothing();
        return format;
    } @catch (NSException *exception) {
        if (error) *error = RecallAudioRefusal(exception);
        return nil;
    }
}

+ (AVAudioFormat *)inputFormatOf:(AVAudioNode *)node error:(NSError **)error {
    @try {
        AVAudioFormat *format = [node inputFormatForBus:0];
        if (!format && error) *error = RecallAudioNothing();
        return format;
    } @catch (NSException *exception) {
        if (error) *error = RecallAudioRefusal(exception);
        return nil;
    }
}

+ (BOOL)installTapOn:(AVAudioNode *)node
          bufferSize:(AVAudioFrameCount)bufferSize
              format:(AVAudioFormat *)format
               block:(AVAudioNodeTapBlock)block
               error:(NSError **)error {
    @try {
        [node installTapOnBus:0 bufferSize:bufferSize format:format block:block];
        return YES;
    } @catch (NSException *exception) {
        if (error) *error = RecallAudioRefusal(exception);
        return NO;
    }
}

+ (BOOL)start:(AVAudioEngine *)engine error:(NSError **)error {
    @try {
        [engine prepare];
        return [engine startAndReturnError:error];
    } @catch (NSException *exception) {
        if (error) *error = RecallAudioRefusal(exception);
        return NO;
    }
}

+ (void)stop:(AVAudioEngine *)engine {
    @try {
        [engine.inputNode removeTapOnBus:0];
    } @catch (NSException *exception) {
        NSLog(@"Recall could not remove the microphone tap: %@", exception.reason);
    }
    @try {
        [engine stop];
    } @catch (NSException *exception) {
        NSLog(@"Recall could not stop the microphone: %@", exception.reason);
    }
}

@end
