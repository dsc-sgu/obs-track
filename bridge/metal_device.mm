#import <Metal/Metal.h>

#include "metal_device.h"

bool track_metal_has_device()
{
    @autoreleasepool {
        return MTLCreateSystemDefaultDevice() != nil;
    }
}
