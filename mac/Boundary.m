#import "Boundary.h"
BOOL ProseClientCall(void (^call)(void)) {
    @try { call(); return YES; }
    @catch (NSException *exception) { return NO; }
}
