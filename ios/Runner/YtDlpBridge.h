#import <Foundation/Foundation.h>

/// The Python interpreter Arion carries for yt-dlp.
@interface ArionPython : NSObject

/// Calls `arion_ytdlp.handle(method, json)` and returns its JSON answer.
/// Safe from any thread but the main one.
+ (nonnull NSString *)call:(nonnull NSString *)method json:(nonnull NSString *)json;

@end
