#include "OpenCVTrackingBridge.h"
#include <limits.h>

namespace {
template <typename Observer>
int32_t observePixelBuffer(CVPixelBufferRef frame, Observer observer) {
    if (!frame || CVPixelBufferGetPixelFormatType(frame) != kCVPixelFormatType_32BGRA) return -1;
    const size_t width = CVPixelBufferGetWidth(frame);
    const size_t height = CVPixelBufferGetHeight(frame);
    if (width > INT32_MAX || height > INT32_MAX
        || CVPixelBufferLockBaseAddress(frame, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) return -1;
    const auto* bytes = static_cast<const uint8_t*>(CVPixelBufferGetBaseAddress(frame));
    const int32_t status = observer(bytes, static_cast<int32_t>(width), static_cast<int32_t>(height),
                                    CVPixelBufferGetBytesPerRow(frame));
    CVPixelBufferUnlockBaseAddress(frame, kCVPixelBufferLock_ReadOnly);
    return status;
}
}

int32_t ms_cv_tracker_step_pixel_buffer(MSOpenCVTracker* tracker, CVPixelBufferRef frame, MSOpenCVObservation* observation) {
    return observePixelBuffer(frame, [&](const uint8_t* bytes, int32_t width, int32_t height, size_t stride) {
        return ms_cv_tracker_step(tracker, bytes, width, height, stride, observation);
    });
}

int32_t ms_cv_camera_step_pixel_buffer(MSCameraMotion* camera, CVPixelBufferRef frame, MSOpenCVPoint* motion) {
    return observePixelBuffer(frame, [&](const uint8_t* bytes, int32_t width, int32_t height, size_t stride) {
        return ms_cv_camera_step(camera, bytes, width, height, stride, motion);
    });
}

int32_t ms_cv_camera_step_background_pixel_buffer(MSCameraMotion* camera, CVPixelBufferRef frame,
                                                  MSOpenCVRect excluded, MSOpenCVPoint* motion) {
    return observePixelBuffer(frame, [&](const uint8_t* bytes, int32_t width, int32_t height, size_t stride) {
        return ms_cv_camera_step_background(camera, bytes, width, height, stride, excluded, motion);
    });
}
