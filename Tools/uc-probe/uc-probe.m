// uc-probe: test tool for the 8BitDo Ultimate C 2.4G receiver and the UltimateC driver.
//
//   uc-probe raw  [--seconds N] [--no-led] [--rumble]
//        Talks to the receiver (USB 2dc8:3106) directly from user space, without the driver.
//        Prints the USB descriptors, sends the Xbox 360 LED command, then prints every
//        interrupt-in packet as hex plus a decoded line. Only works while the driver is NOT
//        installed (the driver owns the interface once it is active).
//   uc-probe hid  [--seconds N]
//        Opens the HID gamepad the driver publishes (045e:028e "Xbox 360" identity, see README)
//        and prints every input report as hex plus a decoded line.
//   uc-probe gc   [--seconds N] [--rumble]
//        Lists GCController devices and prints every change of the extended gamepad profile.
//        --rumble plays a short haptic pulse through GCController (tests the rumble path).
//   uc-probe all  [--seconds N]           hid + gc at the same time (default).
//
// Reads only. Sends no keystrokes or clicks. Ctrl-C to stop.

#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/hid/IOHIDManager.h>
#import <IOKit/usb/IOUSBLib.h>
#import <IOUSBHost/IOUSBHost.h>
#import <GameController/GameController.h>
#import <CoreHaptics/CoreHaptics.h>

static const uint16_t kReceiverVID = 0x2dc8;
static const uint16_t kReceiverPID = 0x3106;
static const uint16_t kIdleReceiverPID = 0x3016;
static const uint16_t kXbox360VID = 0x045e;
static const uint16_t kXbox360PID = 0x028e;

static NSString *hexString(const uint8_t *p, size_t n) {
    NSMutableString *s = [NSMutableString string];
    for (size_t i = 0; i < n; i++) [s appendFormat:@"%02x%s", p[i], i + 1 < n ? " " : ""];
    return s;
}

static NSString *stamp(void) {
    static NSDateFormatter *f;
    if (!f) { f = [NSDateFormatter new]; f.dateFormat = @"HH:mm:ss.SSS"; }
    return [f stringFromDate:[NSDate date]];
}

// Decodes a 20-byte XInput (Xbox 360 wired) input report. Returns nil for other packet types.
static NSString *decodeXInput(const uint8_t *p, size_t n) {
    if (n < 2) return @"(short)";
    if (p[0] != 0x00) {
        switch (p[0]) {
            case 0x01: return [NSString stringWithFormat:@"LED status %@", hexString(p, n)];
            case 0x02: return @"(type 0x02 status)";
            case 0x03: return @"rumble status";
            case 0x08: return [NSString stringWithFormat:@"connection status 0x%02x", n > 1 ? p[1] : 0];
            default:   return [NSString stringWithFormat:@"(packet type 0x%02x)", p[0]];
        }
    }
    if (n < 14 || p[1] < 0x14) return [NSString stringWithFormat:@"(input, short length %zu)", n];
    uint8_t b2 = p[2], b3 = p[3];
    NSMutableArray *on = [NSMutableArray array];
    const char *n2[8] = {"Up", "Down", "Left", "Right", "Start", "Back", "L3", "R3"};
    const char *n3[8] = {"LB", "RB", "Guide", "?", "A", "B", "X", "Y"};
    for (int i = 0; i < 8; i++) if (b2 & (1 << i)) [on addObject:@(n2[i])];
    for (int i = 0; i < 8; i++) if (b3 & (1 << i)) [on addObject:@(n3[i])];
    int16_t lx = (int16_t)(p[6] | p[7] << 8), ly = (int16_t)(p[8] | p[9] << 8);
    int16_t rx = (int16_t)(p[10] | p[11] << 8), ry = (int16_t)(p[12] | p[13] << 8);
    return [NSString stringWithFormat:@"LT=%3u RT=%3u L=(%6d,%6d) R=(%6d,%6d) [%@]",
            p[4], p[5], lx, ly, rx, ry, [on componentsJoinedByString:@" "]];
}

#pragma mark - raw USB mode

@interface RawProbe : NSObject
@property BOOL sendLED, rumble;
@end

@implementation RawProbe {
    dispatch_queue_t _q;
    IOUSBHostDevice *_dev;
    IOUSBHostInterface *_intf;
    IOUSBHostPipe *_in, *_out;
    NSMutableData *_buf;
    uint8_t _last[32];
    NSUInteger _lastLen;
    NSUInteger _count;
}

- (instancetype)init {
    if ((self = [super init])) _q = dispatch_queue_create("uc-probe.usb", DISPATCH_QUEUE_SERIAL);
    return self;
}

- (io_service_t)findService:(CFMutableDictionaryRef)match waitSeconds:(double)secs {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:secs];
    do {
        CFRetain(match);
        io_service_t s = IOServiceGetMatchingService(kIOMainPortDefault, match);
        if (s) { CFRelease(match); return s; }
        [NSThread sleepForTimeInterval:0.2];
    } while ([end timeIntervalSinceNow] > 0);
    CFRelease(match);
    return 0;
}

- (void)printConfig:(const IOUSBConfigurationDescriptor *)cfg {
    printf("Configuration: %u interface(s), total length %u\n", cfg->bNumInterfaces, USBToHost16(cfg->wTotalLength));
    printf("  raw: %s\n", hexString((const uint8_t *)cfg, USBToHost16(cfg->wTotalLength)).UTF8String);
    const IOUSBInterfaceDescriptor *i = NULL;
    while ((i = IOUSBGetNextInterfaceDescriptor(cfg, (const IOUSBDescriptorHeader *)i))) {
        printf("  interface %u alt %u class %02x/%02x/%02x, %u endpoint(s)\n", i->bInterfaceNumber,
               i->bAlternateSetting, i->bInterfaceClass, i->bInterfaceSubClass, i->bInterfaceProtocol, i->bNumEndpoints);
        const IOUSBEndpointDescriptor *e = NULL;
        while ((e = IOUSBGetNextEndpointDescriptor(cfg, i, (const IOUSBDescriptorHeader *)e))) {
            static const char *types[4] = {"control", "isoch", "bulk", "interrupt"};
            printf("    endpoint 0x%02x %s, max packet %u, interval %u\n", e->bEndpointAddress,
                   types[e->bmAttributes & 3], USBToHost16(e->wMaxPacketSize), e->bInterval);
        }
    }
}

- (BOOL)open {
    io_service_t idle = [self findService:[IOUSBHostDevice createMatchingDictionaryWithVendorID:@(kReceiverVID) productID:@(kIdleReceiverPID) bcdDevice:nil deviceClass:nil deviceSubclass:nil deviceProtocol:nil speed:nil productIDArray:nil] waitSeconds:0];
    if (idle) { printf("Receiver is in IDLE mode (2dc8:3016): the controller is off or asleep. Waiting for it...\n"); IOObjectRelease(idle); }

    io_service_t devService = [self findService:[IOUSBHostDevice createMatchingDictionaryWithVendorID:@(kReceiverVID) productID:@(kReceiverPID) bcdDevice:nil deviceClass:nil deviceSubclass:nil deviceProtocol:nil speed:nil productIDArray:nil] waitSeconds:60];
    if (!devService) { fprintf(stderr, "No 2dc8:3106 receiver found (is the controller on?)\n"); return NO; }

    NSError *err = nil;
    _dev = [[IOUSBHostDevice alloc] initWithIOService:devService options:IOUSBHostObjectInitOptionsNone queue:_q error:&err
                                      interestHandler:^(IOUSBHostObject *o, uint32_t type, void *arg) {
        if (type == kIOMessageServiceIsTerminated) printf("%s receiver removed (unplugged, or controller went to sleep)\n", stamp().UTF8String);
    }];
    if (!_dev) { IOObjectRelease(devService); }
    if (!_dev) { fprintf(stderr, "Could not open the receiver: %s\n(If the UltimateC driver is active it owns the device: use 'uc-probe hid' instead.)\n", err.localizedDescription.UTF8String); return NO; }

    const IOUSBDeviceDescriptor *dd = _dev.deviceDescriptor;
    printf("Device: %04x:%04x bcdDevice %04x class %02x/%02x/%02x, product \"%s\"\n", USBToHost16(dd->idVendor), USBToHost16(dd->idProduct),
           USBToHost16(dd->bcdDevice), dd->bDeviceClass, dd->bDeviceSubClass, dd->bDeviceProtocol,
           [[_dev stringWithIndex:dd->iProduct error:nil] UTF8String] ?: "?");

    const IOUSBConfigurationDescriptor *cfg = [_dev configurationDescriptorWithIndex:0 error:&err];
    if (!cfg) { fprintf(stderr, "No configuration descriptor: %s\n", err.localizedDescription.UTF8String); return NO; }
    [self printConfig:cfg];

    if (![_dev configureWithValue:cfg->bConfigurationValue matchInterfaces:YES error:&err]) {
        fprintf(stderr, "configure failed: %s\n", err.localizedDescription.UTF8String); return NO;
    }

    // The new interfaces are not registered for matching (no driver wants them), so look for them
    // as children of the device instead of using IOServiceGetMatchingService.
    io_service_t intfService = 0;
    for (int tries = 0; tries < 50 && !intfService; tries++) {
        io_iterator_t it = 0;
        IORegistryEntryGetChildIterator(devService, kIOServicePlane, &it);
        io_service_t child;
        while ((child = IOIteratorNext(it))) {
            CFTypeRef num = IORegistryEntryCreateCFProperty(child, CFSTR("bInterfaceNumber"), kCFAllocatorDefault, 0);
            BOOL isIntf0 = IOObjectConformsTo(child, "IOUSBHostInterface") && num && [(__bridge NSNumber *)num intValue] == 0;
            if (num) CFRelease(num);
            if (isIntf0 && !intfService) intfService = child; else IOObjectRelease(child);
        }
        IOObjectRelease(it);
        if (!intfService) [NSThread sleepForTimeInterval:0.1];
    }
    IOObjectRelease(devService);
    if (!intfService) { fprintf(stderr, "Interface 0 did not appear\n"); return NO; }
    _intf = [[IOUSBHostInterface alloc] initWithIOService:intfService options:IOUSBHostObjectInitOptionsNone queue:_q error:&err interestHandler:nil];
    IOObjectRelease(intfService);
    if (!_intf) { fprintf(stderr, "Could not open interface 0: %s\n", err.localizedDescription.UTF8String); return NO; }

    const IOUSBEndpointDescriptor *e = NULL;
    while ((e = IOUSBGetNextEndpointDescriptor(_intf.configurationDescriptor, _intf.interfaceDescriptor, (const IOUSBDescriptorHeader *)e))) {
        if ((e->bmAttributes & 3) != 3) continue;
        IOUSBHostPipe *p = [_intf copyPipeWithAddress:e->bEndpointAddress error:&err];
        if (e->bEndpointAddress & 0x80) { if (!_in) _in = p; } else { if (!_out) _out = p; }
    }
    if (!_in) { fprintf(stderr, "No interrupt-in endpoint on interface 0\n"); return NO; }
    printf("Using interrupt-in 0x%02x%s\n", (unsigned)_in.endpointAddress, _out ? [NSString stringWithFormat:@", interrupt-out 0x%02x", (unsigned)_out.endpointAddress].UTF8String : " (no out endpoint)");
    return YES;
}

- (void)write:(const uint8_t *)bytes length:(size_t)n what:(const char *)what {
    if (!_out) return;
    NSMutableData *d = [_intf ioDataWithCapacity:n error:nil];
    memcpy(d.mutableBytes, bytes, n);
    NSUInteger done = 0; NSError *err = nil;
    BOOL ok = [_out sendIORequestWithData:d bytesTransferred:&done completionTimeout:0 error:&err];
    printf("%s sent %s: %s%s\n", stamp().UTF8String, what, hexString(bytes, n).UTF8String, ok ? "" : [NSString stringWithFormat:@" FAILED (%@)", err.localizedDescription].UTF8String);
}

- (void)readNext {
    __weak RawProbe *weakSelf = self;
    NSError *err = nil;
    if (![_in enqueueIORequestWithData:_buf completionTimeout:0 error:&err completionHandler:^(IOReturn status, NSUInteger bytes) {
        [weakSelf completed:status bytes:bytes];
    }]) fprintf(stderr, "read enqueue failed: %s\n", err.localizedDescription.UTF8String);
}

- (void)completed:(IOReturn)status bytes:(NSUInteger)n {
    if (status != kIOReturnSuccess) {
        printf("%s read ended: 0x%08x%s\n", stamp().UTF8String, status, status == kIOReturnAborted ? " (aborted)" : "");
        if (status == kIOReturnNotResponding || status == kIOReturnNoDevice || status == kIOReturnAborted) return;
        [_in clearStallWithError:nil];
        [self readNext];
        return;
    }
    const uint8_t *p = _buf.bytes;
    _count++;
    // Print every packet that differs from the previous one (the pad repeats identical reports).
    if (n != _lastLen || memcmp(p, _last, n) != 0) {
        printf("%s #%-6lu %2lu bytes: %-60s %s\n", stamp().UTF8String, (unsigned long)_count, (unsigned long)n,
               hexString(p, n).UTF8String, decodeXInput(p, n).UTF8String);
        memcpy(_last, p, MIN(n, sizeof(_last)));
        _lastLen = n;
    }
    [self readNext];
}

- (BOOL)runForSeconds:(double)secs {
    if (![self open]) return NO;
    _buf = [_intf ioDataWithCapacity:64 error:nil];
    dispatch_sync(_q, ^{ [self readNext]; });
    if (self.sendLED) {
        static const uint8_t led[3] = {0x01, 0x03, 0x06}; // player 1 LED on
        [self write:led length:3 what:"LED"];
    }
    if (self.rumble) {
        static const uint8_t on[8] = {0x00, 0x08, 0x00, 0x60, 0x60, 0x00, 0x00, 0x00};
        static const uint8_t off[8] = {0x00, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00};
        [self write:on length:8 what:"rumble on"];
        [NSThread sleepForTimeInterval:0.4];
        [self write:off length:8 what:"rumble off"];
    }
    printf("Reading. Press buttons and move the sticks%s.\n", secs > 0 ? [NSString stringWithFormat:@" (for %.0f s)", secs].UTF8String : "; Ctrl-C to stop");
    [[NSRunLoop currentRunLoop] runUntilDate:secs > 0 ? [NSDate dateWithTimeIntervalSinceNow:secs] : [NSDate distantFuture]];
    [_in abortWithOption:IOUSBHostAbortOptionSynchronous error:nil];
    printf("%lu packets received\n", (unsigned long)_count);
    [_intf destroy];
    [_dev destroy];
    return YES;
}
@end

#pragma mark - HID mode

static void hidInput(void *ctx, IOReturn result, void *sender, IOHIDReportType type, uint32_t reportID, uint8_t *report, CFIndex len) {
    static uint8_t last[64]; static CFIndex lastLen;
    if (len == lastLen && memcmp(report, last, (size_t)len) == 0) return;
    memcpy(last, report, MIN((size_t)len, sizeof(last))); lastLen = len;
    printf("%s HID  %2ld bytes: %-60s %s\n", stamp().UTF8String, (long)len, hexString(report, (size_t)len).UTF8String, decodeXInput(report, (size_t)len).UTF8String);
}

static void hidMatched(void *ctx, IOReturn result, void *sender, IOHIDDeviceRef dev) {
    NSString *(^prop)(CFStringRef) = ^NSString *(CFStringRef k) { id v = (__bridge id)IOHIDDeviceGetProperty(dev, k); return v ? [v description] : @"-"; };
    printf("%s HID device attached: \"%s\" by \"%s\", transport %s, driver %s\n", stamp().UTF8String, prop(CFSTR(kIOHIDProductKey)).UTF8String,
           prop(CFSTR(kIOHIDManufacturerKey)).UTF8String, prop(CFSTR(kIOHIDTransportKey)).UTF8String, prop(CFSTR("UltimateCDriver")).UTF8String);
    static uint8_t buf[64];
    IOHIDDeviceRegisterInputReportCallback(dev, buf, sizeof(buf), hidInput, NULL);
}

static void hidRemoved(void *ctx, IOReturn result, void *sender, IOHIDDeviceRef dev) {
    printf("%s HID device removed\n", stamp().UTF8String);
}

static void startHID(void) {
    IOHIDManagerRef m = IOHIDManagerCreate(kCFAllocatorDefault, kIOHIDOptionsTypeNone);
    NSDictionary *match = @{@kIOHIDVendorIDKey: @(kXbox360VID), @kIOHIDProductIDKey: @(kXbox360PID)};
    IOHIDManagerSetDeviceMatching(m, (__bridge CFDictionaryRef)match);
    IOHIDManagerRegisterDeviceMatchingCallback(m, hidMatched, NULL);
    IOHIDManagerRegisterDeviceRemovalCallback(m, hidRemoved, NULL);
    IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetMain(), kCFRunLoopDefaultMode);
    IOReturn r = IOHIDManagerOpen(m, kIOHIDOptionsTypeNone);
    if (r != kIOReturnSuccess) printf("IOHIDManagerOpen: 0x%08x (Input Monitoring permission may be needed for this terminal)\n", r);
    printf("Watching for the driver's HID gamepad (%04x:%04x)...\n", kXbox360VID, kXbox360PID);
}

#pragma mark - GameController mode

static NSString *gcState(GCExtendedGamepad *g) {
    NSMutableArray *on = [NSMutableArray array];
    void (^b)(GCControllerButtonInput *, NSString *) = ^(GCControllerButtonInput *btn, NSString *name) { if (btn.isPressed) [on addObject:name]; };
    b(g.buttonA, @"A"); b(g.buttonB, @"B"); b(g.buttonX, @"X"); b(g.buttonY, @"Y");
    b(g.leftShoulder, @"LB"); b(g.rightShoulder, @"RB");
    b(g.buttonMenu, @"Menu"); b(g.buttonOptions, @"Options"); b(g.buttonHome, @"Home");
    b(g.leftThumbstickButton, @"L3"); b(g.rightThumbstickButton, @"R3");
    b(g.dpad.up, @"Up"); b(g.dpad.down, @"Down"); b(g.dpad.left, @"Left"); b(g.dpad.right, @"Right");
    return [NSString stringWithFormat:@"LT=%.2f RT=%.2f L=(%+.2f,%+.2f) R=(%+.2f,%+.2f) [%@]",
            g.leftTrigger.value, g.rightTrigger.value,
            g.leftThumbstick.xAxis.value, g.leftThumbstick.yAxis.value,
            g.rightThumbstick.xAxis.value, g.rightThumbstick.yAxis.value,
            [on componentsJoinedByString:@" "]];
}

static NSMutableArray *gHapticEngines;

static void rumbleGC(GCController *c) {
    if (!c.haptics) { printf("  controller reports no haptics support\n"); return; }
    CHHapticEngine *engine = [c.haptics createEngineWithLocality:GCHapticsLocalityDefault];
    if (!engine) { printf("  could not create haptic engine\n"); return; }
    NSError *err = nil;
    if (![engine startAndReturnError:&err]) { printf("  haptic engine start failed: %s\n", err.localizedDescription.UTF8String); return; }
    CHHapticEvent *ev = [[CHHapticEvent alloc] initWithEventType:CHHapticEventTypeHapticContinuous
        parameters:@[[[CHHapticEventParameter alloc] initWithParameterID:CHHapticEventParameterIDHapticIntensity value:0.8]]
        relativeTime:0 duration:0.5];
    CHHapticPattern *pat = [[CHHapticPattern alloc] initWithEvents:@[ev] parameters:@[] error:&err];
    id<CHHapticPatternPlayer> player = [engine createPlayerWithPattern:pat error:&err];
    if (![player startAtTime:CHHapticTimeImmediate error:&err]) printf("  haptic play failed: %s\n", err.localizedDescription.UTF8String);
    else printf("%s GC   rumble: playing 0.5 s pulse\n", stamp().UTF8String);
    if (!gHapticEngines) gHapticEngines = [NSMutableArray array];
    [gHapticEngines addObject:engine];
}

static void attachGC(GCController *c, BOOL rumble) {
    printf("%s GC   controller connected: \"%s\", category \"%s\", extendedGamepad=%s, haptics=%s\n", stamp().UTF8String,
           c.vendorName.UTF8String ?: "?", c.productCategory.UTF8String ?: "?", c.extendedGamepad ? "yes" : "no", c.haptics ? "yes" : "no");
    if (c.extendedGamepad) {
        __block NSString *last = nil;
        c.extendedGamepad.valueChangedHandler = ^(GCExtendedGamepad *g, GCControllerElement *el) {
            NSString *s = gcState(g);
            if ([s isEqualToString:last]) return;
            last = s;
            printf("%s GC   %s\n", stamp().UTF8String, s.UTF8String);
        };
    }
    if (rumble) rumbleGC(c);
}

static void startGC(BOOL rumble) {
    GCController.shouldMonitorBackgroundEvents = YES;
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    [nc addObserverForName:GCControllerDidConnectNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) { attachGC(n.object, rumble); }];
    [nc addObserverForName:GCControllerDidDisconnectNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        printf("%s GC   controller disconnected: \"%s\"\n", stamp().UTF8String, [n.object vendorName].UTF8String ?: "?");
    }];
    [GCController startWirelessControllerDiscoveryWithCompletionHandler:nil];
    printf("Watching GameController framework (GCController)...\n");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (GCController.controllers.count == 0) printf("%s GC   no controllers known to GameController yet\n", stamp().UTF8String);
    });
}

#pragma mark - main

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        NSString *mode = argc > 1 && argv[1][0] != '-' ? @(argv[1]) : @"all";
        double secs = 0; BOOL led = YES, rumble = NO;
        for (int i = 1; i < argc; i++) {
            if (!strcmp(argv[i], "--seconds") && i + 1 < argc) secs = atof(argv[++i]);
            else if (!strcmp(argv[i], "--no-led")) led = NO;
            else if (!strcmp(argv[i], "--rumble")) rumble = YES;
            else if (!strcmp(argv[i], "-h") || !strcmp(argv[i], "--help")) mode = @"help";
        }
        if ([mode isEqualToString:@"raw"]) {
            RawProbe *p = [RawProbe new];
            p.sendLED = led; p.rumble = rumble;
            return [p runForSeconds:secs] ? 0 : 1;
        }
        if ([mode isEqualToString:@"hid"] || [mode isEqualToString:@"all"]) startHID();
        if ([mode isEqualToString:@"gc"] || [mode isEqualToString:@"all"]) startGC(rumble);
        if (![@[@"hid", @"gc", @"all"] containsObject:mode]) {
            printf("usage: uc-probe raw|hid|gc|all [--seconds N] [--no-led] [--rumble]\n");
            return 2;
        }
        [[NSRunLoop mainRunLoop] runUntilDate:secs > 0 ? [NSDate dateWithTimeIntervalSinceNow:secs] : [NSDate distantFuture]];
    }
    return 0;
}
