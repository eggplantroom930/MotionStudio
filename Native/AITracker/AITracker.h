#pragma once

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct MSAITracker MSAITracker;
MSAITracker *ms_ai_open(const char *path);
void ms_ai_close(MSAITracker *tracker);
void ms_ai_stop(MSAITracker *tracker);
// Input is flattened B,T,C,H,W; outputs are B,T,N,2 and B,T,N.
int32_t ms_ai_run(MSAITracker *tracker, float *video, float *queries, float *points, float *confidence);

#ifdef __cplusplus
}
#endif
