#include "OpenCVTrackingBridge.h"
#include <limits.h>

int32_t ms_cv_tracker_step_pixel_buffer(MSOpenCVTracker* tracker, CVPixelBufferRef frame,
                                       MSOpenCVObservation* observation) {
    if (!frame || CVPixelBufferGetPixelFormatType(frame) != kCVPixelFormatType_32BGRA) return -1;
    const size_t width = CVPixelBufferGetWidth(frame);
    const size_t height = CVPixelBufferGetHeight(frame);
    if (width > INT32_MAX || height > INT32_MAX
        || CVPixelBufferLockBaseAddress(frame, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) return -1;
    const auto* bytes = static_cast<const uint8_t*>(CVPixelBufferGetBaseAddress(frame));
    const int32_t status = ms_cv_tracker_step(tracker, bytes, static_cast<int32_t>(width), static_cast<int32_t>(height),
                                              CVPixelBufferGetBytesPerRow(frame), observation);
    CVPixelBufferUnlockBaseAddress(frame, kCVPixelBufferLock_ReadOnly);
    return status;
}
