#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface ObjCException : NSObject
// Callers must discard the affected audio engine after an exception.
+ (BOOL)catching:(NS_NOESCAPE dispatch_block_t)block
           error:(NSError **)error NS_SWIFT_NAME(catching(_:));
@end

NS_ASSUME_NONNULL_END
