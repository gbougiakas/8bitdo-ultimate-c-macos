#include <os/log.h>
#include <DriverKit/IOLib.h>
#include <USBDriverKit/IOUSBHostDevice.h>
#include <USBDriverKit/USBDriverKitDefs.h>

#include "UltimateCUSBDevice.h"

#define LOG(fmt, ...) os_log(OS_LOG_DEFAULT, "UltimateC: " fmt, ##__VA_ARGS__)

kern_return_t
IMPL(UltimateCUSBDevice, Start)
{
    kern_return_t ret = Start(provider, SUPERDISPATCH);
    if (ret != kIOReturnSuccess) {
        LOG("device: super Start failed 0x%x", ret);
        return ret;
    }

    IOUSBHostDevice *device = OSDynamicCast(IOUSBHostDevice, provider);
    if (device == nullptr) {
        LOG("device: provider is not an IOUSBHostDevice");
        return kIOReturnNoDevice;
    }

    ret = device->Open(this, 0, 0);
    if (ret != kIOReturnSuccess) {
        LOG("device: Open failed 0x%x", ret);
        return ret;
    }

    // The receiver has a single configuration (value 1). matchInterfaces=true lets the
    // interface it creates be matched by UltimateCGamepad.
    const IOUSBConfigurationDescriptor *config = device->CopyConfigurationDescriptor((uint8_t)0);
    uint8_t value = config != nullptr ? config->bConfigurationValue : 1;
    if (config != nullptr) {
        IOUSBHostFreeDescriptor(config);
    }
    ret = device->SetConfiguration(value, true);
    LOG("device: SetConfiguration(%u) -> 0x%x", value, ret);
    device->Close(this, 0);
    if (ret != kIOReturnSuccess) {
        return ret;
    }

    return RegisterService();
}

kern_return_t
IMPL(UltimateCUSBDevice, Stop)
{
    LOG("device: Stop");
    return Stop(provider, SUPERDISPATCH);
}
