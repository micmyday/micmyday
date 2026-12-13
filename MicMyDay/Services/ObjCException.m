#import "ObjCException.h"

@implementation ObjCException
+ (BOOL)catching:(NS_NOESCAPE dispatch_block_t)block error:(NSError **)error {
    @try {
        block();
        return YES;
    } @catch (NSException *exception) {
        if (error != NULL) {
            *error = [NSError errorWithDomain:@"com.micmyday.AudioEngine"
                                         code:0
                                     userInfo:@{NSLocalizedDescriptionKey: exception.reason ?: exception.name}];
        }
        return NO;
    }
}
@end
