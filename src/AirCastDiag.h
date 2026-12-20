#import <Foundation/Foundation.h>

// Lightweight on-screen diagnostics. Posts a notification for each log line so
// the ViewController can render it into a debug overlay without any delegate wiring.
static NSString * const kAirCastDiagNotification = @"AirCastDiagNotification";

static inline void AirCastDiag(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *line = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    if (!line) return;
    // Also emit to the system log so a USB-connected Mac can capture it live
    // via Console.app / idevicesyslog. Works even for sideloaded builds.
    NSLog(@"AirCastDiag %@", line);
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:kAirCastDiagNotification
                                                            object:nil
                                                          userInfo:@{ @"line": line }];
    });
}
