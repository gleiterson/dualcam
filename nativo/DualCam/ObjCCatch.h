#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Executa um bloco e captura exceções do Objective-C (o AVFoundation lança
/// NSException quando recusa um ajuste). Devolve a mensagem do erro, ou nil se deu certo.
@interface ObjCCatch : NSObject
+ (nullable NSString *)run:(NS_NOESCAPE void (^)(void))block;
@end

NS_ASSUME_NONNULL_END
