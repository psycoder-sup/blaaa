#import <Foundation/Foundation.h>
#import <Sparkle/Sparkle.h>

static void require(BOOL condition, NSString *message)
{
    if (!condition) {
        fprintf(stderr, "FAIL: %s\n", message.UTF8String);
        exit(1);
    }
}

@interface Probe : NSObject <SPUUserDriver, SPUUpdaterDelegate>
@property (nonatomic) BOOL cancelCheck;
@property (nonatomic) NSUInteger cycles;
@property (nonatomic) NSUInteger offers;
@property (nonatomic) NSUInteger cancellations;
@property (nonatomic, strong) NSError *presentedError;
@end

@implementation Probe
- (void)showUpdatePermissionRequest:(SPUUpdatePermissionRequest *)request reply:(void (^)(SUUpdatePermissionResponse *))reply
{
    require(NO, @"Unexpected permission request");
}

- (void)showUserInitiatedUpdateCheckWithCancellation:(void (^)(void))cancellation
{
    if (self.cancelCheck) {
        self.cancelCheck = NO;
        self.cancellations++;
        dispatch_async(dispatch_get_main_queue(), cancellation);
    }
}

- (void)showUpdateFoundWithAppcastItem:(SUAppcastItem *)item state:(SPUUserUpdateState *)state reply:(void (^)(SPUUserUpdateChoice))reply
{
    require([item.versionString isEqualToString:@"9999"], @"Unexpected offered version");
    require(item.signingValidationStatus == SPUAppcastSigningValidationStatusSucceeded, @"Expected a verified signed feed");
    self.offers++;
    reply(SPUUserUpdateChoiceDismiss);
}

- (void)showUpdateReleaseNotesWithDownloadData:(SPUDownloadData *)data {}
- (void)showUpdateReleaseNotesFailedToDownloadWithError:(NSError *)error {}
- (void)showUpdateNotFoundWithError:(NSError *)error acknowledgement:(void (^)(void))acknowledgement
{
    require(NO, [NSString stringWithFormat:@"Unexpected no-update result: %@", error]);
}

- (void)showUpdaterError:(NSError *)error acknowledgement:(void (^)(void))acknowledgement
{
    require(self.presentedError == nil, @"Reported an error more than once in one cycle");
    self.presentedError = error;
    acknowledgement();
}

- (void)showDownloadInitiatedWithCancellation:(void (^)(void))cancellation { require(NO, @"Unexpected update download"); }
- (void)showDownloadDidReceiveExpectedContentLength:(uint64_t)length {}
- (void)showDownloadDidReceiveDataOfLength:(uint64_t)length {}
- (void)showDownloadDidStartExtractingUpdate { require(NO, @"Unexpected update extraction"); }
- (void)showExtractionReceivedProgress:(double)progress {}
- (void)showReadyToInstallAndRelaunch:(void (^)(SPUUserUpdateChoice))reply { require(NO, @"Unexpected installation"); }
- (void)showInstallingUpdateWithApplicationTerminated:(BOOL)terminated retryTerminatingApplication:(void (^)(void))retry { require(NO, @"Unexpected termination request"); }
- (void)showUpdateInstalledAndRelaunched:(BOOL)relaunched acknowledgement:(void (^)(void))acknowledgement { require(NO, @"Unexpected relaunch"); }
- (void)dismissUpdateInstallation {}

- (void)updater:(SPUUpdater *)updater didFinishUpdateCycleForUpdateCheck:(SPUUpdateCheck)check error:(NSError *)error
{
    self.cycles++;
}
@end

static NSError *check(SPUUpdater *updater, Probe *probe)
{
    probe.presentedError = nil;
    NSUInteger nextCycle = probe.cycles + 1;
    require(updater.canCheckForUpdates, @"Updater did not recover between checks");
    [updater checkForUpdates];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:10];
    while (probe.cycles < nextCycle && deadline.timeIntervalSinceNow > 0) {
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    require(probe.cycles == nextCycle && updater.canCheckForUpdates, @"Update cycle did not finish");
    return probe.presentedError;
}

static void printError(NSError *error)
{
    for (NSError *cause = error; cause != nil; cause = cause.userInfo[NSUnderlyingErrorKey]) {
        printf("  %s %ld %s\n", cause.domain.UTF8String, (long)cause.code, cause.localizedDescription.UTF8String);
    }
}

int main(int argc, const char *argv[])
{
    @autoreleasepool {
        require(argc == 3, @"Usage: sparkle-checks HOST_BUNDLE {offline|http|read-only}");
        NSBundle *host = [NSBundle bundleWithPath:@(argv[1])];
        require(host != nil, @"Host bundle not found");
        NSString *mode = @(argv[2]);
        Probe *probe = [Probe new];
        SPUUpdater *updater = [[SPUUpdater alloc] initWithHostBundle:host applicationBundle:host userDriver:probe delegate:probe];
        NSError *startupError = nil;
        require([updater startUpdater:&startupError], startupError.description ?: @"Could not start Sparkle");
        NSError *error = check(updater, probe);
        require([error.domain isEqualToString:SUSparkleErrorDomain], @"Expected a Sparkle error");
        printError(error);
        if ([mode isEqualToString:@"read-only"]) {
            require(error.code == SURunningFromDiskImageError, @"Expected Sparkle's disk image error");
            require(error.userInfo[NSLocalizedRecoverySuggestionErrorKey] != nil, @"Missing copy-to-Applications guidance");
            require(probe.offers == 0, @"Offered an update from read-only media");
            puts("PASS: real read-only disk image fails before update discovery");
        } else {
            require(error.code == SUDownloadError, @"Expected appcast retrieval error");
            NSError *cause = error.userInfo[NSUnderlyingErrorKey];
            if ([mode isEqualToString:@"offline"]) {
                while (cause != nil && ![cause.domain isEqualToString:NSURLErrorDomain]) {
                    cause = cause.userInfo[NSUnderlyingErrorKey];
                }
                require([cause.domain isEqualToString:NSURLErrorDomain] &&
                        (cause.code == NSURLErrorCannotConnectToHost || cause.code == NSURLErrorNotConnectedToInternet ||
                         cause.code == NSURLErrorNetworkConnectionLost),
                        @"Expected a transport failure with no HTTP response");
                puts("PASS: offline transport failure is distinct from an HTTP response");
            } else {
                while (cause != nil && ![cause.localizedDescription containsString:@"(404)"]) {
                    cause = cause.userInfo[NSUnderlyingErrorKey];
                }
                require(cause != nil, @"Expected an HTTP 404");
                require(check(updater, probe) == nil && probe.offers == 1, @"Retry did not offer the signed update");
                probe.cancelCheck = YES;
                require(check(updater, probe) == nil && probe.cancellations == 1 && probe.offers == 1, @"Cancel allowed a late offer");
                require(check(updater, probe) == nil && probe.offers == 2, @"Updater could not retry after cancel");
                puts("PASS: HTTP 404, signed-feed retry, decline, check cancellation, and subsequent retry");
            }
        }
    }
    return 0;
}
