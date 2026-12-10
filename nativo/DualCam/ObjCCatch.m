#import "ObjCCatch.h"

@implementation ObjCCatch

+ (nullable NSString *)run:(NS_NOESCAPE void (^)(void))block {
    @try {
        block();
        return nil;
    }
    @catch (NSException *exception) {
        return [NSString stringWithFormat:@"%@: %@", exception.name, exception.reason ?: @"sem detalhe"];
    }
}

@end
