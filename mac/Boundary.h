#import <Foundation/Foundation.h>
/// AppKit may raise an Objective-C exception if an input client disappears.
BOOL ProseClientCall(void (^ _Nonnull call)(void));
