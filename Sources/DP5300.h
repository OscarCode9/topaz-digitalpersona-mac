#pragma once
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/usb/IOUSBLib.h>
#include <unistd.h>

typedef IOUSBDeviceInterface320 **DPDevice;
static DPDevice dpOpen(void) {
  CFMutableDictionaryRef match = IOServiceMatching("IOUSBHostDevice");
  if (!match)
    return NULL;
  int vendor = 0x05ba, product = 0x000e;
  CFNumberRef vid = CFNumberCreate(NULL, kCFNumberIntType, &vendor);
  CFNumberRef pid = CFNumberCreate(NULL, kCFNumberIntType, &product);
  CFDictionarySetValue(match, CFSTR("idVendor"), vid);
  CFDictionarySetValue(match, CFSTR("idProduct"), pid);
  CFRelease(vid);
  CFRelease(pid);
  io_iterator_t iter = 0;
  if (IOServiceGetMatchingServices(kIOMainPortDefault, match, &iter))
    return NULL;
  io_service_t first = IOIteratorNext(iter), second = IOIteratorNext(iter);
  IOObjectRelease(iter);
  if (!first)
    return NULL;
  if (second) {
    IOObjectRelease(first);
    IOObjectRelease(second);
    return NULL;
  }
  IOCFPlugInInterface **plugin = NULL;
  SInt32 score = 0;
  IOReturn status = IOCreatePlugInInterfaceForService(
      first, kIOUSBDeviceUserClientTypeID, kIOCFPlugInInterfaceID, &plugin,
      &score);
  IOObjectRelease(first);
  if (status || !plugin)
    return NULL;
  DPDevice dev = NULL;
  (*plugin)->QueryInterface(
      plugin, CFUUIDGetUUIDBytes(kIOUSBDeviceInterfaceID320), (LPVOID *)&dev);
  (*plugin)->Release(plugin);
  UInt16 revision = 0;
  if (dev &&
      ((*dev)->GetDeviceReleaseNumber(dev, &revision) || revision != 0x0101)) {
    (*dev)->Release(dev);
    return NULL;
  }
  return dev;
}
static void dpClose(DPDevice device) { (*device)->Release(device); }

// 5300 UVC extension unit 6 on interface 0, selector 7. One-byte
// sensor reads use a SET_CUR address request followed by GET_CUR.
static bool dpTransfer(DPDevice dev, bool read, UInt8 packet[11]) {
  IOUSBDevRequestTO req = {.noDataTimeout = 300,
                           .completionTimeout = 500,
                           .bmRequestType = read ? 0xa1 : 0x21,
                           .bRequest = read ? 0x81 : 1,
                           .wIndex = 0x600,
                           .wValue = 0x700,
                           .wLength = 11,
                           .pData = packet};
  IOReturn result = (*dev)->DeviceRequestTO(dev, &req);
  return !result && req.wLenDone == 11;
}
static int dpRead(DPDevice dev, int reg) {
  UInt8 request[11] = {1, reg >> 8, reg & 255};
  if (!dpTransfer(dev, false, request))
    return -1;
  usleep(2000);
  return dpTransfer(dev, true, request) && request[0] == 0xa1 &&
                 request[1] == 0x81
             ? request[3]
             : -1;
}

static bool dpSet(DPDevice dev, int reg, int value) {
  if (reg != 0xf002 && reg != 0x13)
    return false;
  if (value < 0 || value > 255 || (reg == 0xf002 && value > 1))
    return false;
  UInt8 bytes[11] = {0x81, reg >> 8, reg & 255, value};
  if (!dpTransfer(dev, false, bytes))
    return false;
  for (int i = 0; i < 3; i++) {
    usleep(50000);
    if (dpRead(dev, reg) == value)
      return true;
  }
  return false;
}
