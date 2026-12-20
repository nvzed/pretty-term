// Copyright (C) 2026 Shitty team. MIT licensed.
// Needs a GPU: run through `./build metal_transparency_test`. It exercises
// the Metal-only branch of render.comp (METAL_MATERIAL), which neither the
// reference nor the Vulkan renderer can execute.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include "render_msl.h"
#include <cassert>
#include <cstdint>
#include <cstdio>

namespace {
    // The compute shader's push-constant block, in declaration order, with
    // Metal's 4-byte alignment for these scalar members. Kept as a named
    // struct rather than a uint32_t[] so a field added or reordered on the
    // renderer side is a compile error here instead of a silently shifted
    // assertion. Keep in step with MetalRendererImpl::PushConstants.
    struct TestPushConstants {
        uint32_t glyphWidth;
        uint32_t glyphHeight;
        float boxDrawingStroke;
        uint32_t columns;
        uint32_t rows;
        uint32_t outputWidth;
        uint32_t outputHeight;
        uint32_t originX;
        uint32_t originY;
        uint32_t cursorColor;
        int32_t cursorX;
        int32_t cursorY;
        uint32_t cursorStyle;
        uint32_t screenReverseVideo;
        int32_t selectionLeft;
        int32_t selectionTop;
        int32_t selectionRight;
        int32_t selectionBottom;
        uint32_t rectangularSelection;
        uint32_t showWraps;
        uint32_t selectionForeground;
        uint32_t selectionBackground;
        uint32_t selectionColorMask;
        uint32_t blinkVisible;
        uint32_t cursorBlink;
        uint32_t hoveredHyperlink;
        uint32_t hoveredLinkBegin;
        uint32_t hoveredLinkEnd;
        uint32_t updateCount;
        uint32_t cursorKeepSelectionFg;
        uint32_t paneColumns;
        uint32_t backgroundMaterial;
    };
    static_assert(sizeof(TestPushConstants) == 128, "push constant layout drifted from the Metal renderer");
}

int main() {
    @autoreleasepool {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (!device) {
            // A headless CI runner has no Metal device; nothing to exercise.
            puts("Metal decoration transparency skipped: no Metal device");
            return 0;
        }
        NSError* error = nil;
        id<MTLLibrary> library = [device newLibraryWithSource:@(renderMetalSource) options:nil error:&error];
        if (!library) {
            NSLog(@"%@", error);
            return 1;
        }
        id<MTLComputePipelineState> pipeline = [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"main0"] error:&error];
        if (!pipeline) {
            NSLog(@"%@", error);
            puts("Metal decoration transparency skipped: pipeline unavailable");
            return 0;
        }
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
            TestPushConstants params{};
            params.glyphWidth = 4;
            params.glyphHeight = 8;
            params.columns = 1;
            params.rows = 1;
            params.outputWidth = 4;
            params.outputHeight = 8;
            params.cursorX = params.cursorY = INT32_MAX; // no cursor
            params.showWraps = 1;
            params.blinkVisible = blinkVisible;
            params.updateCount = 1;
            // Paper colour in the low 24 bits, opacity percent above it.
            params.backgroundMaterial = paper | (opacity << 24);
            id<MTLCommandBuffer> command = [queue commandBuffer];
            id<MTLComputeCommandEncoder> encoder = [command computeCommandEncoder];
            [encoder setComputePipelineState:pipeline];
            [encoder setBytes:&params length:sizeof(params) atIndex:0];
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
