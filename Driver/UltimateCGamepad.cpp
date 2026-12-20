#include <os/log.h>
#include <DriverKit/IOLib.h>
#include <DriverKit/IOBufferMemoryDescriptor.h>
#include <DriverKit/IOMemoryMap.h>
#include <DriverKit/OSCollections.h>
#include <DriverKit/IOTimerDispatchSource.h>
#include <DriverKit/IODispatchQueue.h>
#include <time.h>
#include <HIDDriverKit/IOHIDDeviceKeys.h>
#include <USBDriverKit/IOUSBHostInterface.h>
#include <USBDriverKit/IOUSBHostPipe.h>
#include <USBDriverKit/AppleUSBDescriptorParsing.h>
#include <USBDriverKit/USBDriverKitDefs.h>

#include "UltimateCGamepad.h"

#define LOG(fmt, ...) os_log(OS_LOG_DEFAULT, "UltimateC: " fmt, ##__VA_ARGS__)

// Identity the HID device is published with: a wired Xbox 360 controller. The GameController
// framework only turns HID devices it knows into GCControllers (see README.md); this one maps
// to Apple's "Xbox 360 Controller" personality (category "xbox") and Xbox 360 haptics.
static const uint32_t kXbox360VendorID  = 0x045e;
static const uint32_t kXbox360ProductID = 0x028e;

static const uint32_t kXInputReportLength = 20;   // 00 14 <buttons:2> <LT> <RT> <LX:2> <LY:2> <RX:2> <RY:2> <6 unused>
static const uint32_t kUSBBufferSize      = 64;
static const uint32_t kMaxConsecutiveErrors = 50;

// HID report descriptor. Byte-for-byte the layout macOS uses for a wired Xbox 360 controller
// (so GameController's Xbox 360 mapping applies unchanged): the input report is the raw XInput
// packet without a report ID, output report 0x31 only announces that output reports exist.
// Rumble arrives as report ID 0 (8 bytes: 00 08 00 <left> <right> 00 00 00) and the player LED
// as report ID 1 (3 bytes: 01 03 <pattern>), both already in XInput wire format.
static const uint8_t kReportDescriptor[] = {
    0x05, 0x01,                     // Usage Page (Generic Desktop)
    0x09, 0x05,                     // Usage (Game Pad)
    0xa1, 0x01,                     // Collection (Application)
    0x05, 0x01,                     //   Usage Page (Generic Desktop)
    0x09, 0x3a,                     //   Usage (Counted Buffer)
    0xa1, 0x02,                     //   Collection (Logical)
    0x75, 0x08, 0x95, 0x02,         //     8 bits x 2
    0x05, 0x01, 0x09, 0x3f, 0x09, 0x3b, //   Usage (Reserved 0x3f), Usage (Byte Count)
    0x81, 0x01,                     //     Input (Constant)            byte 0: type, byte 1: length
    0x75, 0x01, 0x15, 0x00, 0x25, 0x01, 0x35, 0x00, 0x45, 0x01,
    0x95, 0x04, 0x05, 0x09, 0x19, 0x0c, 0x29, 0x0f,
    0x81, 0x02,                     //     Input: buttons 12-15        byte 2 bits 0-3: d-pad up, down, left, right
    0x75, 0x01, 0x15, 0x00, 0x25, 0x01, 0x35, 0x00, 0x45, 0x01,
    0x95, 0x04, 0x05, 0x09, 0x09, 0x09, 0x09, 0x0a, 0x09, 0x07, 0x09, 0x08,
    0x81, 0x02,                     //     Input: buttons 9,10,7,8     byte 2 bits 4-7: start, back, L3, R3
    0x75, 0x01, 0x15, 0x00, 0x25, 0x01, 0x35, 0x00, 0x45, 0x01,
    0x95, 0x03, 0x05, 0x09, 0x09, 0x05, 0x09, 0x06, 0x09, 0x0b,
    0x81, 0x02,                     //     Input: buttons 5,6,11       byte 3 bits 0-2: LB, RB, guide
    0x75, 0x01, 0x95, 0x01,
    0x81, 0x01,                     //     Input (Constant)            byte 3 bit 3
    0x75, 0x01, 0x15, 0x00, 0x25, 0x01, 0x35, 0x00, 0x45, 0x01,
    0x95, 0x04, 0x05, 0x09, 0x19, 0x01, 0x29, 0x04,
    0x81, 0x02,                     //     Input: buttons 1-4          byte 3 bits 4-7: A, B, X, Y
    0x75, 0x08, 0x15, 0x00, 0x26, 0xff, 0x00, 0x35, 0x00, 0x46, 0xff, 0x00,
    0x95, 0x02, 0x05, 0x01, 0x09, 0x32, 0x09, 0x35,
    0x81, 0x02,                     //     Input: Z, Rz                bytes 4-5: left, right trigger
    0x75, 0x10, 0x16, 0x00, 0x80, 0x26, 0xff, 0x7f, 0x36, 0x00, 0x80, 0x46, 0xff, 0x7f,
    0x05, 0x01, 0x09, 0x01,         //     Usage (Pointer)
    0xa1, 0x00,                     //     Collection (Physical)
    0x95, 0x02, 0x05, 0x01, 0x09, 0x30, 0x09, 0x31,
    0x81, 0x02,                     //       Input: X, Y               bytes 6-9: left stick (int16 LE)
    0xc0,                           //     End Collection
    0x05, 0x01, 0x09, 0x01,         //     Usage (Pointer)
    0xa1, 0x00,                     //     Collection (Physical)
    0x95, 0x02, 0x05, 0x01, 0x09, 0x33, 0x09, 0x34,
    0x81, 0x02,                     //       Input: Rx, Ry             bytes 10-13: right stick (int16 LE)
    0xc0,                           //     End Collection
    0x75, 0x08, 0x95, 0x06,
    0x81, 0x01,                     //     Input (Constant)            bytes 14-19
    0x06, 0x00, 0xff,               //     Usage Page (Vendor 0xFF00)
    0x15, 0x00, 0x26, 0xff, 0x00,
    0x85, 0x31,                     //     Report ID (0x31)
    0x09, 0x01, 0x75, 0x08, 0x95, 0x4d,
    0x91, 0x02,                     //     Output: 77 bytes
    0xc0,                           //   End Collection
    0xc0,                           // End Collection
};
static_assert(sizeof(kReportDescriptor) == 212, "Xbox 360 report descriptor is 212 bytes");

enum OutSlot { kSlotRumble = 0, kSlotLED = 1, kSlotCount = 2 };

// "Connected" pulse played each time the controller connects to the receiver.
static const uint8_t  kConnectRumbleStrength = 0xa0;   // of 0xff, both motors
static const uint64_t kConnectRumbleNanoseconds = 300ull * 1000 * 1000;

struct UltimateCGamepad_IVars {
    IOUSBHostInterface       *interface;
    IOUSBHostPipe            *inPipe;
    IOUSBHostPipe            *outPipe;
    IOBufferMemoryDescriptor *inBuffer;
    IOBufferMemoryDescriptor *outBuffer;
    IOBufferMemoryDescriptor *reportBuffer;
    OSAction                 *readAction;
    OSAction                 *writeAction;
    IOTimerDispatchSource    *rumbleTimer;
    OSAction                 *rumbleTimerAction;

    bool     stopping;
    bool     readPending;
    bool     writeBusy;
    bool     lastReportActive;            // last report sent to HID had something pressed/moved
    uint32_t consecutiveErrors;
    bool     connectPulseActive;          // the connect pulse is playing and no app has rumbled since
    bool     controllerAbsent;            // receiver reported the controller gone (08 status)

    uint8_t  pending[kSlotCount][8];      // latest rumble / LED command waiting to be written
    uint8_t  pendingLength[kSlotCount];

    uint16_t bcdDevice;
    uint32_t locationID;
};

#pragma mark - helpers

static bool reportIsActive(const uint8_t *r)
{
    // Anything other than "nothing pressed, triggers released, sticks centred"?
    if (r[2] | r[3] | r[4] | r[5]) return true;
    for (int i = 6; i < 14; i++) if (r[i]) return true;
    return false;
}

static void queueRead(UltimateCGamepad *self, UltimateCGamepad_IVars *ivars);
static void flushWrites(UltimateCGamepad_IVars *ivars);
static void queueWrite(UltimateCGamepad_IVars *ivars, OutSlot slot, const uint8_t *bytes, uint8_t length);

// Short rumble that tells the player the controller is connected; RumbleTimer ends it.
static void playConnectPulse(UltimateCGamepad_IVars *ivars)
{
    if (ivars->rumbleTimer == nullptr || ivars->outPipe == nullptr) return;
    const uint8_t on[8] = { 0x00, 0x08, 0x00, kConnectRumbleStrength, kConnectRumbleStrength, 0x00, 0x00, 0x00 };
    queueWrite(ivars, kSlotRumble, on, sizeof(on));
    ivars->connectPulseActive = true;
    ivars->rumbleTimer->WakeAtTime(kIOTimerClockUptimeRaw,
                                   clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + kConnectRumbleNanoseconds, 0);
}

// Sends a report to the HID stack. reportBytes is a full 20-byte XInput input report.
static void publishReport(UltimateCGamepad *self, UltimateCGamepad_IVars *ivars, const uint8_t *reportBytes, uint64_t timestamp)
{
    IOAddressSegment range = {};
    if (ivars->reportBuffer == nullptr || ivars->reportBuffer->GetAddressRange(&range) != kIOReturnSuccess) return;
    memcpy((void *)range.address, reportBytes, kXInputReportLength);
    ivars->reportBuffer->SetLength(kXInputReportLength);
    kern_return_t ret = self->handleReport(timestamp, ivars->reportBuffer, kXInputReportLength, kIOHIDReportTypeInput, 0);
    if (ret != kIOReturnSuccess) LOG("handleReport failed 0x%x", ret);
    ivars->lastReportActive = reportIsActive(reportBytes);
}

// Releases every button and centres the sticks, so nothing stays held when the controller
// disconnects, sleeps or the transfer fails.
static void publishNeutral(UltimateCGamepad *self, UltimateCGamepad_IVars *ivars, const char *why)
{
    if (!ivars->lastReportActive) return;
    uint8_t neutral[kXInputReportLength] = { 0x00, 0x14 };
    LOG("releasing all inputs (%{public}s)", why);
    publishReport(self, ivars, neutral, mach_absolute_time());
}

static void queueWrite(UltimateCGamepad_IVars *ivars, OutSlot slot, const uint8_t *bytes, uint8_t length)
{
    if (length > sizeof(ivars->pending[slot])) return;
    memcpy(ivars->pending[slot], bytes, length);
    ivars->pendingLength[slot] = length;
    flushWrites(ivars);
}

// Writes the next pending command if the out pipe is idle. Only the latest rumble and LED value
// is kept, so a burst of rumble updates never queues up behind a slow transfer.
static void flushWrites(UltimateCGamepad_IVars *ivars)
{
    if (ivars->stopping || ivars->writeBusy || ivars->outPipe == nullptr) return;
    for (int slot = 0; slot < kSlotCount; slot++) {
        uint8_t length = ivars->pendingLength[slot];
        if (length == 0) continue;
        IOAddressSegment range = {};
        if (ivars->outBuffer->GetAddressRange(&range) != kIOReturnSuccess) return;
        memcpy((void *)range.address, ivars->pending[slot], length);
        ivars->outBuffer->SetLength(length);
        ivars->pendingLength[slot] = 0;
        kern_return_t ret = ivars->outPipe->AsyncIO(ivars->outBuffer, length, ivars->writeAction, 0);
        if (ret == kIOReturnSuccess) {
            ivars->writeBusy = true;
            return;
        }
        LOG("out AsyncIO failed 0x%x", ret);
    }
}

static void queueRead(UltimateCGamepad *self, UltimateCGamepad_IVars *ivars)
{
    if (ivars->stopping || ivars->readPending || ivars->inPipe == nullptr) return;
    ivars->inBuffer->SetLength(kUSBBufferSize);
    kern_return_t ret = ivars->inPipe->AsyncIO(ivars->inBuffer, kUSBBufferSize, ivars->readAction, 0);
    if (ret == kIOReturnSuccess) {
        ivars->readPending = true;
    } else {
        LOG("in AsyncIO failed 0x%x", ret);
        publishNeutral(self, ivars, "read could not be queued");
    }
}

#pragma mark - lifecycle

bool UltimateCGamepad::init()
{
    if (!super::init()) return false;
    ivars = IONewZero(UltimateCGamepad_IVars, 1);
    return ivars != nullptr;
}

void UltimateCGamepad::free()
{
    if (ivars != nullptr) {
        OSSafeReleaseNULL(ivars->readAction);
        OSSafeReleaseNULL(ivars->writeAction);
        OSSafeReleaseNULL(ivars->rumbleTimerAction);
        OSSafeReleaseNULL(ivars->rumbleTimer);
        OSSafeReleaseNULL(ivars->inBuffer);
        OSSafeReleaseNULL(ivars->outBuffer);
        OSSafeReleaseNULL(ivars->reportBuffer);
        OSSafeReleaseNULL(ivars->inPipe);
        OSSafeReleaseNULL(ivars->outPipe);
        OSSafeReleaseNULL(ivars->interface);
    }
    IOSafeDeleteNULL(ivars, UltimateCGamepad_IVars, 1);
    super::free();
}

kern_return_t
IMPL(UltimateCGamepad, Start)
{
    // IOUserHIDDevice::Start calls handleStart, then newDeviceDescription/newReportDescriptor.
    kern_return_t ret = Start(provider, SUPERDISPATCH);
    if (ret != kIOReturnSuccess) {
        LOG("gamepad: super Start failed 0x%x", ret);
        ivars->stopping = true;
        if (ivars->inPipe != nullptr) ivars->inPipe->Abort(kIOUSBAbortSynchronous, kIOReturnAborted, nullptr);
        if (ivars->outPipe != nullptr) ivars->outPipe->Abort(kIOUSBAbortSynchronous, kIOReturnAborted, nullptr);
        if (ivars->interface != nullptr) ivars->interface->Close(this, 0);
        Stop(provider, SUPERDISPATCH);
        return ret;
    }
    ret = RegisterService();
    LOG("gamepad: started, RegisterService -> 0x%x", ret);
    return ret;
}

bool UltimateCGamepad::handleStart(IOService *provider)
{
    if (!super::handleStart(provider)) return false;

    ivars->interface = OSDynamicCast(IOUSBHostInterface, provider);
    if (ivars->interface == nullptr) {
        LOG("gamepad: provider is not an IOUSBHostInterface");
        return false;
    }
    ivars->interface->retain();

    kern_return_t ret = ivars->interface->Open(this, 0, nullptr);
    if (ret != kIOReturnSuccess) {
        LOG("gamepad: interface Open failed 0x%x", ret);
        OSSafeReleaseNULL(ivars->interface);
        return false;
    }

    // Find the interrupt endpoints (0x84 in / 0x05 out on the Ultimate C receiver).
    const IOUSBConfigurationDescriptor *config = ivars->interface->CopyConfigurationDescriptor();
    if (config != nullptr) {
        const IOUSBInterfaceDescriptor *intf = ivars->interface->GetInterfaceDescriptor(config);
        const IOUSBEndpointDescriptor *ep = nullptr;
        while (intf != nullptr && (ep = IOUSBGetNextEndpointDescriptor(config, intf, (const IOUSBDescriptorHeader *)ep)) != nullptr) {
            if (IOUSBGetEndpointType(ep) != kIOUSBEndpointTypeInterrupt) continue;
            IOUSBHostPipe **slot = IOUSBGetEndpointDirection(ep) == kIOUSBEndpointDirectionIn ? &ivars->inPipe : &ivars->outPipe;
            if (*slot == nullptr) {
                ret = ivars->interface->CopyPipe(IOUSBGetEndpointAddress(ep), slot);
                LOG("gamepad: pipe 0x%02x -> 0x%x", IOUSBGetEndpointAddress(ep), ret);
            }
        }
        IOUSBHostFreeDescriptor(config);
    }
    if (ivars->inPipe == nullptr) {
        LOG("gamepad: no interrupt-in endpoint");
        return false;
    }

    // Identity details for the HID description.
    OSDictionary *props = nullptr;
    if (provider->CopyProperties(&props) == kIOReturnSuccess && props != nullptr) {
        if (OSNumber *n = OSDynamicCast(OSNumber, props->getObject("bcdDevice"))) ivars->bcdDevice = (uint16_t)n->unsigned32BitValue();
        if (OSNumber *n = OSDynamicCast(OSNumber, props->getObject("locationID"))) ivars->locationID = n->unsigned32BitValue();
        props->release();
    }

    if (ivars->interface->CreateIOBuffer(kIOMemoryDirectionInOut, kUSBBufferSize, &ivars->inBuffer) != kIOReturnSuccess ||
        // The out buffer must be InOut: a kIOMemoryDirectionOut buffer is mapped read-only in the
        // driver, and filling it crashed the driver (SIGBUS in memmove, tested on 2026-12-20).
        (ivars->outPipe != nullptr && ivars->interface->CreateIOBuffer(kIOMemoryDirectionInOut, kUSBBufferSize, &ivars->outBuffer) != kIOReturnSuccess) ||
        IOBufferMemoryDescriptor::Create(kIOMemoryDirectionInOut, kXInputReportLength, 0, &ivars->reportBuffer) != kIOReturnSuccess ||
        CreateActionReadComplete(0, &ivars->readAction) != kIOReturnSuccess ||
        CreateActionWriteComplete(0, &ivars->writeAction) != kIOReturnSuccess) {
        LOG("gamepad: buffer/action allocation failed");
        return false;
    }

    // Startup sequence. The Ultimate C receiver sends no input reports at all until it gets an
    // XInput LED command (tested on the real receiver: nothing in 30 s without it, reports at
    // once with it). Set the player-1 LED, as the Linux xpad driver does for Xbox 360 pads.
    static const uint8_t led[3] = { 0x01, 0x03, 0x06 };
    queueWrite(ivars, kSlotLED, led, sizeof(led));

    // The receiver only shows up as 2dc8:3106 while a controller is connected (it is "IDLE"
    // 2dc8:3016 otherwise), so starting here means "controller just connected": rumble briefly.
    IODispatchQueue *queue = nullptr;
    if (CopyDispatchQueue(kIOServiceDefaultQueueName, &queue) == kIOReturnSuccess && queue != nullptr) {
        if (IOTimerDispatchSource::Create(queue, &ivars->rumbleTimer) == kIOReturnSuccess &&
            CreateActionRumbleTimer(0, &ivars->rumbleTimerAction) == kIOReturnSuccess) {
            ivars->rumbleTimer->SetHandler(ivars->rumbleTimerAction);
        }
        queue->release();
    }
    playConnectPulse(ivars);

    queueRead(this, ivars);
    return ivars->readPending;
}

kern_return_t
IMPL(UltimateCGamepad, Stop)
{
    LOG("gamepad: Stop");
    publishNeutral(this, ivars, "stop");
    ivars->stopping = true;
    if (ivars->rumbleTimer != nullptr) ivars->rumbleTimer->SetEnable(false);
    if (ivars->inPipe != nullptr) ivars->inPipe->Abort(kIOUSBAbortSynchronous, kIOReturnAborted, nullptr);
    if (ivars->outPipe != nullptr) ivars->outPipe->Abort(kIOUSBAbortSynchronous, kIOReturnAborted, nullptr);
    if (ivars->interface != nullptr) ivars->interface->Close(this, 0);
    return Stop(provider, SUPERDISPATCH);
}

#pragma mark - HID description

OSDictionary *UltimateCGamepad::newDeviceDescription()
{
    OSDictionary *d = OSDictionary::withCapacity(16);
    if (d == nullptr) return nullptr;

    auto setNumber = [d](const char *key, uint64_t value) {
        if (OSNumber *n = OSNumber::withNumber(value, 32)) { d->setObject(key, n); n->release(); }
    };
    auto setString = [d](const char *key, const char *value) {
        if (OSString *s = OSString::withCString(value)) { d->setObject(key, s); s->release(); }
    };

    setNumber(kIOHIDVendorIDKey, kXbox360VendorID);
    setNumber(kIOHIDProductIDKey, kXbox360ProductID);
    setNumber(kIOHIDVersionNumberKey, ivars->bcdDevice);
    setNumber(kIOHIDLocationIDKey, ivars->locationID);
    setNumber(kIOHIDCountryCodeKey, 0);
    setNumber(kIOHIDPrimaryUsagePageKey, 0x01);   // Generic Desktop
    setNumber(kIOHIDPrimaryUsageKey, 0x05);       // Game Pad
    setNumber(kIOHIDReportIntervalKey, 2000);     // µs; endpoint 0x84 polls every 2 ms
    setString(kIOHIDTransportKey, "USB");
    setString(kIOHIDManufacturerKey, "8BitDo");
    setString(kIOHIDProductKey, "Ultimate C 2.4G Wireless Controller");
    setString("UltimateCDriver", "UltimateCGamepad");  // marks devices published by this driver

    // GameController's kernel matcher (AppleGCHIDUserEventDriver::probe in
    // AppleGameControllerPersonality.kext, macOS 27.3) rejects a HID device that a dext
    // publishes when the device's IOUserClass and CFBundleIdentifier are both strings and
    // the bundle id does not start with "com.apple.". The Xbox 360 personality has no
    // GCIOMatchVirtual override, so without this the pad never reaches GameController
    // ("GameControllerSupport" = No). The description's keys become properties of this
    // device, so the bundle id is stored again as data: same bytes, but no longer a string.
    OSDictionary *own = nullptr;
    if (CopyProperties(&own) == kIOReturnSuccess && own != nullptr) {
        if (OSString *bundle = OSDynamicCast(OSString, own->getObject("CFBundleIdentifier"))) {
            if (OSData *data = OSData::withBytes(bundle->getCStringNoCopy(), bundle->getLength())) {
                d->setObject("CFBundleIdentifier", data);
                data->release();
            }
        }
        own->release();
    }
    return d;
}

OSData *UltimateCGamepad::newReportDescriptor()
{
    return OSData::withBytes(kReportDescriptor, sizeof(kReportDescriptor));
}

#pragma mark - reports

kern_return_t UltimateCGamepad::getReport(IOMemoryDescriptor *report, IOHIDReportType reportType, IOOptionBits options,
                                          uint32_t completionTimeout, OSAction *action)
{
    return kIOReturnUnsupported;
}

kern_return_t UltimateCGamepad::setReport(IOMemoryDescriptor *report, IOHIDReportType reportType, IOOptionBits options,
                                          uint32_t completionTimeout, OSAction *action)
{
    if (reportType != kIOHIDReportTypeOutput || report == nullptr) return kIOReturnUnsupported;
    if (ivars->outPipe == nullptr || ivars->stopping) return kIOReturnNotReady;

    uint8_t reportID = options & 0xff;
    uint64_t length = 0;
    report->GetLength(&length);

    IOMemoryMap *map = nullptr;
    kern_return_t ret = report->CreateMapping(kIOMemoryMapReadOnly, 0, 0, 0, 0, &map);
    if (ret != kIOReturnSuccess || map == nullptr) return ret != kIOReturnSuccess ? ret : kIOReturnNoMemory;
    const uint8_t *bytes = (const uint8_t *)map->GetAddress();
    if (map->GetLength() < length) length = map->GetLength();

    ret = kIOReturnUnsupported;
    if (reportID == 0 && length >= 5 && bytes[0] == 0x00) {
        // Rumble: 00 08 00 <left/large motor> <right/small motor> 00 00 00
        const uint8_t rumble[8] = { 0x00, 0x08, 0x00, bytes[3], bytes[4], 0x00, 0x00, 0x00 };
        ivars->connectPulseActive = false;   // an app's rumble wins over the connect pulse
        queueWrite(ivars, kSlotRumble, rumble, sizeof(rumble));
        ret = kIOReturnSuccess;
    } else if (reportID == 1 && length >= 3 && bytes[0] == 0x01) {
        // Player LED: 01 03 <pattern>
        const uint8_t led[3] = { 0x01, 0x03, bytes[2] };
        queueWrite(ivars, kSlotLED, led, sizeof(led));
        ret = kIOReturnSuccess;
    } else {
        LOG("setReport: ignored output report id %u, %llu bytes", reportID, length);
    }
    map->release();

    if (action != nullptr) {
        CompleteReport(action, ret, ret == kIOReturnSuccess ? (uint32_t)length : 0);
        return kIOReturnSuccess;
    }
    return ret;
}

void
IMPL(UltimateCGamepad, ReadComplete)
{
    ivars->readPending = false;
    if (ivars->stopping) return;

    if (status == kIOReturnSuccess) {
        ivars->consecutiveErrors = 0;
        IOAddressSegment range = {};
        if (ivars->inBuffer->GetAddressRange(&range) == kIOReturnSuccess && actualByteCount >= 2) {
            const uint8_t *p = (const uint8_t *)range.address;
            if (p[0] == 0x00 && p[1] >= kXInputReportLength && actualByteCount >= kXInputReportLength) {
                publishReport(this, ivars, p, completionTimestamp);
            } else if (p[0] == 0x08 && (p[1] & 0x80) == 0) {
                // Wireless-receiver style "controller disconnected" status.
                ivars->controllerAbsent = true;
                publishNeutral(this, ivars, "controller disconnected");
            } else if (p[0] == 0x08 && (p[1] & 0x80) != 0 && ivars->controllerAbsent) {
                // Reconnected without the receiver re-enumerating.
                ivars->controllerAbsent = false;
                playConnectPulse(ivars);
            }
            // Other packets (01 LED status, 02/03 status) carry no input.
        }
    } else if (status == kIOReturnAborted || status == kIOReturnNoDevice || status == kIOReturnNotAttached ||
               status == kIOReturnOffline) {
        // Device going away: unplugged, or the receiver re-enumerating as "IDLE" when the
        // controller sleeps. Stop() follows; make sure nothing stays pressed meanwhile.
        publishNeutral(this, ivars, "transfer ended");
        return;
    } else {
        publishNeutral(this, ivars, "transfer error");
        if (++ivars->consecutiveErrors > kMaxConsecutiveErrors) {
            LOG("gamepad: giving up after %u read errors (last 0x%x)", ivars->consecutiveErrors, status);
            return;
        }
        ivars->inPipe->ClearStall(true);
    }
    queueRead(this, ivars);
}

void
IMPL(UltimateCGamepad, RumbleTimer)
{
    if (ivars->stopping || !ivars->connectPulseActive) return;
    ivars->connectPulseActive = false;
    static const uint8_t off[8] = { 0x00, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 };
    queueWrite(ivars, kSlotRumble, off, sizeof(off));
}

void
IMPL(UltimateCGamepad, WriteComplete)
{
    ivars->writeBusy = false;
    if (status != kIOReturnSuccess && status != kIOReturnAborted) LOG("write failed 0x%x", status);
    flushWrites(ivars);
}
