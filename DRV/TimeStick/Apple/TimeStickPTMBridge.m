#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/IOCFPlugIn.h>
#import <IOKit/usb/IOUSBLib.h>
#import <mach/mach_time.h>
#import "TimeStickPTMCorrelation.h"

@protocol ISPCSPTMNative <NSObject>
- (NSDictionary *)sampleSerial:(NSString *)serial mac:(NSString *)mac;
- (void)close;
@end

// Native macOS code loaded by the Catalyst app. All calls belong to one serial
// worker queue. Interface 1 remains with CoreMIDI; only IN requests are sent.
@interface ISPCSPTMBridge : NSObject <ISPCSPTMNative>
@end
@implementation ISPCSPTMBridge {
    IOUSBInterfaceInterface550 **_port;
    BOOL _opened;
    io_service_t _device;
    NSNumber *_session;
    NSString *_serial, *_mac;
}
static id prop(io_service_t service, NSString *key) {
    return CFBridgingRelease(IORegistryEntryCreateCFProperty(service, (__bridge CFStringRef)key, kCFAllocatorDefault, 0));
}
static NSDictionary *failure(NSString *message) { return @{ @"error": message }; }
- (void)close {
    if (_port) {
        if (_opened) (*_port)->USBInterfaceClose(_port);
        (*_port)->Release(_port);
    }
    _port = NULL; _opened = NO;
    if (_device) IOObjectRelease(_device);
    _device = 0; _session = nil; _serial = nil; _mac = nil;
}
- (void)dealloc { [self close]; }
- (NSString *)openSerial:(NSString *)serial mac:(NSString *)mac {
    if (_port) {
        if (![_serial isEqual:serial] || ![_mac isEqual:mac] || ![_session isEqual:prop(_device, @"sessionID")])
            return @"The selected TimeStick USB attachment changed. Synchronize again.";
        return nil;
    }
    io_iterator_t iterator = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iterator) != KERN_SUCCESS)
        return @"USB device discovery is unavailable.";
    unsigned matches = 0; io_service_t candidate;
    while ((candidate = IOIteratorNext(iterator))) {
        if ([prop(candidate, @"idVendor") unsignedIntValue] == 0xb95 &&
            [prop(candidate, @"idProduct") unsignedIntValue] == 0x1790 &&
            [prop(candidate, @"USB Serial Number") isEqual:serial]) {
            matches++;
            if (!_device) { _device = candidate; IOObjectRetain(candidate); }
        }
        IOObjectRelease(candidate);
    }
    IOObjectRelease(iterator);
    if (matches != 1) { [self close]; return @"The selected TimeStick is absent or ambiguous."; }
    _session = prop(_device, @"sessionID");
    io_service_t control = 0; unsigned interfaces = 0;
    if (IORegistryEntryGetChildIterator(_device, kIOServicePlane, &iterator) == KERN_SUCCESS) {
        while ((candidate = IOIteratorNext(iterator))) {
            if (IOObjectConformsTo(candidate, "IOUSBHostInterface") &&
                [prop(candidate, @"bInterfaceNumber") unsignedIntValue] == 0 &&
                [prop(candidate, @"bInterfaceClass") unsignedIntValue] == 1 &&
                [prop(candidate, @"bInterfaceSubClass") unsignedIntValue] == 1) {
                interfaces++;
                if (!control) { control = candidate; IOObjectRetain(candidate); }
            }
            IOObjectRelease(candidate);
        }
        IOObjectRelease(iterator);
    }
    if (interfaces != 1 || !_session) {
        if (control) IOObjectRelease(control);
        [self close]; return @"The TimeStick PTM control interface is unavailable.";
    }
    // IOUSBLib is covered by com.apple.security.device.usb. Do not open the
    // IOUSBHost framework user client or request a temporary sandbox exception.
    IOCFPlugInInterface **plugin = NULL;
    SInt32 score = 0;
    IOReturn status = IOCreatePlugInInterfaceForService(control, kIOUSBInterfaceUserClientTypeID,
        kIOCFPlugInInterfaceID, &plugin, &score);
    IOObjectRelease(control);
    if (status == kIOReturnSuccess && plugin) {
        HRESULT query = (*plugin)->QueryInterface(plugin, CFUUIDGetUUIDBytes(kIOUSBInterfaceInterfaceID550),
            (LPVOID *)&_port);
        if (query != S_OK) status = kIOReturnUnsupported;
    }
    if (plugin) (*plugin)->Release(plugin);
    if (status != kIOReturnSuccess || !_port) {
        [self close]; return @"USB control access was refused.";
    }
    status = (*_port)->USBInterfaceOpen(_port);
    if (status != kIOReturnSuccess) {
        [self close]; return @"The TimeStick control interface is busy or unavailable.";
    }
    _opened = YES;
    NSMutableData *data = [NSMutableData dataWithLength:6];
    IOUSBDevRequestTO request = {.bmRequestType=0xc0,.bRequest=1,.wValue=0x10,.wIndex=6,.wLength=6,
        .pData=data.mutableBytes,.noDataTimeout=100,.completionTimeout=100};
    status = (*_port)->ControlRequestTO(_port, 0, &request);
    const uint8_t *bytes = data.bytes;
    NSString *actual = [NSString stringWithFormat:@"%02x:%02x:%02x:%02x:%02x:%02x",bytes[0],bytes[1],bytes[2],bytes[3],bytes[4],bytes[5]];
    if (status != kIOReturnSuccess || request.wLenDone != 6 || ![actual isEqual:mac] || ![_session isEqual:prop(_device,@"sessionID")]) {
        [self close]; return @"USB and MIDI device identities do not match.";
    }
    _serial = [serial copy]; _mac = [mac copy];
    return nil;
}
- (NSDictionary *)sampleSerial:(NSString *)serial mac:(NSString *)mac {
    @autoreleasepool {
        if (!serial.length || serial.length > 31 || mac.length != 17) return failure(@"Invalid PTM device identity.");
        NSString *opening = [self openSerial:serial mac:mac];
        if (opening) return failure(opening);
        mach_timebase_info_data_t tb; mach_timebase_info(&tb);
        const long double nsPerTick=(long double)tb.numer/tb.denom;
        AbsoluteTime ignored = {0, 0}; UInt64 frame = 0;
        ts_apple_frame_read previous={0,0,0};
        previous.before=mach_absolute_time();
        IOReturn status=(*_port)->GetBusFrameNumber(_port,&frame,&ignored);
        previous.after=mach_absolute_time();previous.frame=frame;
        if(status!=kIOReturnSuccess) return failure(@"USB frame counter is unavailable on this controller.");
        uint64_t reference=0,started=previous.before;uint32_t bracketNs=0;
        // Some IOUSBLib compatibility drivers timestamp retrieval, even for
        // GetBusFrameNumberWithTime, and quantize microframes to whole frames.
        // Observe one real counter transition instead. This bounded worker-queue
        // poll never resets USB, claims MIDI, or trusts a fabricated edge time.
        for(unsigned reads=0;reads<16384;reads++) {
            ts_apple_frame_read current={0,0,0};current.before=mach_absolute_time();
            if((current.before-started)*nsPerTick>20000000.L) break;
            status=(*_port)->GetBusFrameNumber(_port,&frame,&ignored);
            current.after=mach_absolute_time();current.frame=frame;
            if(status!=kIOReturnSuccess) return failure(@"USB frame counter read failed.");
            int edge=ts_apple_frame_edge(previous,current,nsPerTick,&reference,&bracketNs);
            if(edge==0) break;
            if(edge==2 && current.frame<previous.frame)
                return failure(@"USB frame counter moved backwards. Synchronize again.");
            // A preempted read is not a usable edge. Take a fresh pair within
            // the same deadline, without widening the permitted bracket.
            previous=current;
        }
        if(!reference) return failure(@"USB frame counter did not advance within its deadline.");
        NSMutableData *data = [NSMutableData dataWithLength:80];
        IOUSBDevRequestTO request = {.bmRequestType=0xc0,.bRequest=0xf3,.wValue=1,.wIndex=0,.wLength=80,
            .pData=data.mutableBytes,.noDataTimeout=100,.completionTimeout=100};
        uint64_t before=mach_absolute_time();
        status = (*_port)->ControlRequestTO(_port, 0, &request);
        uint64_t after = mach_absolute_time();
        if (status != kIOReturnSuccess || request.wLenDone != 80) return failure(@"Incomplete PTM capture.");
        if (![_session isEqual:prop(_device,@"sessionID")]) return failure(@"USB disconnected during PTM capture.");
        ts_apple_ptm_pair pair;
        int result = ts_apple_ptm_frame_pair_decode(data.bytes,data.length,frame,reference,before,after,
            nsPerTick,&pair);
        if (result) return @{ @"error":@"PTM capture is not ready or failed its timing checks.", @"validationStatus":@(result), @"raw":data };
        if (pair.estimated_host_ticks < 0 || pair.estimated_host_ticks >= 0x1p64L)
            return failure(@"PTM host timestamp overflow.");
        return @{ @"version":@2, @"serial":_serial, @"mac":_mac, @"session":_session,
            @"hostTicks":@((uint64_t)floorl(pair.estimated_host_ticks + 0.5L)),
            @"beforeTicks":@(before), @"afterTicks":@(after), @"referenceTicks":@(reference),
            @"hostMicroframe":@(frame * 8), @"seconds":@(pair.seconds), @"nanoseconds":@(pair.nanoseconds),
            @"captureWindowNs":@(pair.capture_window_ns), @"generation":@(pair.generation), @"sequence":@(pair.sequence),
            @"referenceBracketNs":@(bracketNs),
            @"referenceUncertaintyNs":@(TS_APPLE_USB_FRAME_UNCERTAINTY_NS+(bracketNs+1)/2),
            @"raw":data, @"accuracyQualified":@NO, @"accessPath":@"iousblib-control-interface-0",
            @"referenceAPI":@"GetBusFrameNumber transition" };
    }
}
@end
