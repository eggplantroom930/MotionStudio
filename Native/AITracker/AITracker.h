#pragma once

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct MSAITracker MSAITracker;
MSAITracker *ms_ai_open(const char *path, int32_t frames);
void ms_ai_close(MSAITracker *tracker);
void ms_ai_stop(MSAITracker *tracker);
// Input is flattened B,T,C,H,W; outputs are B,T,N,2 and B,T,N.
int32_t ms_ai_run(MSAITracker *tracker, float *video, float *queries, float *points, float *confidence);

typedef struct MSOpticalFlow MSOpticalFlow;
MSOpticalFlow *ms_flow_open(const char *path);
void ms_flow_close(MSOpticalFlow *flow);
void ms_flow_stop(MSOpticalFlow *flow);
// Inputs are two 256 × 256 planar RGB frames in [0,255]. Output is planar XY flow in pixels.
int32_t ms_flow_run(MSOpticalFlow *flow, float *first, float *second, float *vectors);

#ifdef __cplusplus
}
#endif

#ifdef __cplusplus
extern "C" {
#endif

typedef struct MSPrivacyDetector MSPrivacyDetector;
typedef struct {
    float x1, y1, x2, y2, score;
} MSPrivacyDetection;

MSPrivacyDetector *ms_privacy_open(const char *path, int32_t edge, int32_t family);
void ms_privacy_close(MSPrivacyDetector *detector);
// The caller supplies planar RGB [0,1] for YOLOv9, or planar BGR [0,255] for YuNet.
int32_t ms_privacy_run(MSPrivacyDetector *detector, float *image, float threshold,
                       MSPrivacyDetection *detections, size_t capacity);

#ifdef __cplusplus
}
#endif

#ifdef __cplusplus
extern "C" {
#endif

typedef struct MSXFeat MSXFeat;
typedef struct {
    float x, y, score;
    float descriptor[64];
} MSXFeatPoint;

MSXFeat *ms_xfeat_open(const char *path);
void ms_xfeat_close(MSXFeat *session);
// One 384 × 384 grayscale image in row-major order, values in [0, 255].
int32_t ms_xfeat_run(MSXFeat *session, float *image, MSXFeatPoint *features, size_t capacity);

#ifdef __cplusplus
}
#endif
