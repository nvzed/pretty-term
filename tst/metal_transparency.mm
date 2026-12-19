// Copyright (C) 2026 Shitty team. MIT licensed.
// ./build render_msl
// clang++ -std=c++20 -fobjc-arc -framework Foundation -framework Metal \
//   -I.build tst/metal_transparency.mm -o metal_transparency && ./metal_transparency
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include "render_msl.h"
#include <cassert>
#include <cstdio>

int main() {
    @autoreleasepool {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        assert(device);
        NSError* error = nil;
        id<MTLLibrary> library = [device newLibraryWithSource:@(renderMetalSource) options:nil error:&error];
        if (!library) {
            NSLog(@"%@", error);
            return 1;
        }
        id<MTLComputePipelineState> pipeline = [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"main0"] error:&error];
        assert(pipeline);
        id<MTLCommandQueue> queue = [device newCommandQueue];
        auto* descriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:4 height:8 mipmapped:NO];
        descriptor.usage = MTLTextureUsageShaderWrite;
        descriptor.storageMode = MTLStorageModeShared;
        id<MTLTexture> output = [device newTextureWithDescriptor:descriptor];
        constexpr uint32_t paper = 0x604020;
        constexpr uint32_t decorations = (1 << 4) | (1 << 6) | (1 << 11) | (1 << 12);
        auto check = [&](uint32_t flags, bool blinkVisible, unsigned opacity, bool hidden) {
            // One space with underline, wrap marker, strike and overline.
            uint32_t cell[12] = {0, 0, 32, decorations | flags, 0xffffff, paper, 0xffffff, 0, UINT32_MAX};
            uint32_t params[32] = {4, 8, 0, 1, 1, 4, 8};
            params[10] = params[11] = UINT32_MAX; // no cursor
            params[19] = 1; // show wraps
            params[23] = blinkVisible;
            params[28] = 1; // update count
            params[31] = paper | (opacity << 24);
            id<MTLCommandBuffer> command = [queue commandBuffer];
            id<MTLComputeCommandEncoder> encoder = [command computeCommandEncoder];
            [encoder setComputePipelineState:pipeline];
            [encoder setBytes:params length:sizeof(params) atIndex:0];
            uint32_t empty = 0;
            [encoder setBytes:&empty length:4 atIndex:1];
            [encoder setBytes:&empty length:4 atIndex:2];
            [encoder setBytes:cell length:sizeof(cell) atIndex:3];
            [encoder setTexture:output atIndex:0];
            [encoder dispatchThreads:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
            [encoder endEncoding];
            [command commit];
            [command waitUntilCompleted];
            assert(command.status == MTLCommandBufferStatusCompleted);
            uint8_t pixels[8][4][4];
            [output getBytes:pixels bytesPerRow:16 fromRegion:MTLRegionMake2D(0, 0, 4, 8) mipmapLevel:0];
            for (int y = 0; y < 8; ++y) {
                for (int x = 0; x < 4; ++x) {
                    bool line = y == 0 || y == 4 || y == 7 || (x == 3 && y % 2 == 0);
                    auto* pixel = pixels[y][x];
                    if (line && !hidden) {
                        assert(pixel[3] == 255);
                    } else {
                        assert(pixel[0] == 32 * opacity / 100 && pixel[1] == 64 * opacity / 100 && pixel[2] == 96 * opacity / 100);
                        assert(abs(pixel[3] - 255 * (int)opacity / 100) <= 1);
                    }
                }
            }
        };
        check(1 << 10, true, 50, true);
        check(1 << 9, false, 50, true);
        check(1 << 9, true, 50, false);
        check(1 << 10, true, 0, true);
        check(0, true, 100, false);
        puts("Metal decoration transparency passed");
    }
}
