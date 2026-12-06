// Pure C planning and bounds for the long screenshot add-on. No UIKit.
#ifndef MIRSA_LONGSHOT_CORE_H
#define MIRSA_LONGSHOT_CORE_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <math.h>

#define LS_MAX_FRAMES 120
#define LS_MAX_HEIGHT_PT 30000.0
#define LS_MAX_PIXELS 24000000ULL      // 96 MB RGBA canvas
#define LS_MAX_SECONDS 45.0

typedef struct {
    double widthPt, visibleHeightPt;
    double startY, endY;       // content coordinates covered, endY exclusive
    double adjTop;             // visible content y = offset + adjTop
    double minOffset, maxOffset;
    double scale;              // requested pixel scale
} LSInput;

typedef struct {
    int frames;
    double offsets[LS_MAX_FRAMES];
    double heightPt;           // output canvas height in points after truncation
    double scale;              // output scale after pixel cap
    uint64_t pixelW, pixelH;
    bool truncated;
    bool valid;
} LSPlan;

static inline double ls_clamp(double v, double lo, double hi) { return v < lo ? lo : (v > hi ? hi : v); }

static inline LSPlan ls_plan(LSInput in) {
    LSPlan p; p.frames = 0; p.heightPt = 0; p.scale = 0; p.pixelW = p.pixelH = 0; p.truncated = false; p.valid = false;
    if (!(in.widthPt >= 1) || !(in.visibleHeightPt >= 1) || !(in.scale >= 1) || !(in.endY > in.startY) ||
        !isfinite(in.startY) || !isfinite(in.endY) || in.maxOffset < in.minOffset) return p;
    double height = in.endY - in.startY;
    if (height > LS_MAX_HEIGHT_PT) { height = LS_MAX_HEIGHT_PT; p.truncated = true; }
    double scale = in.scale;
    // Reduce scale first so the pixel budget holds, down to 1x, then cut the height.
    while (scale > 1.0 && in.widthPt * scale * height * scale > (double)LS_MAX_PIXELS) scale -= 1.0;
    if (in.widthPt * scale * height * scale > (double)LS_MAX_PIXELS) {
        double maxH = floor((double)LS_MAX_PIXELS / (in.widthPt * scale)) / scale;
        if (maxH < in.visibleHeightPt) return p; // absurdly wide, refuse
        height = maxH; p.truncated = true;
    }
    double y = in.startY; int n = 0;
    while (y < in.startY + height) {
        if (n >= LS_MAX_FRAMES) { p.truncated = true; height = y - in.startY; break; }
        p.offsets[n++] = ls_clamp(y - in.adjTop, in.minOffset, in.maxOffset);
        y += in.visibleHeightPt;
    }
    p.frames = n; p.heightPt = height; p.scale = scale;
    p.pixelW = (uint64_t)ceil(in.widthPt * scale); p.pixelH = (uint64_t)ceil(height * scale);
    p.valid = n > 0 && p.pixelH > 0;
    return p;
}
// Canvas y (points, relative to the start of the capture) where a frame taken at actual offset lands.
static inline double ls_canvas_y(double actualOffset, double adjTop, double startY) { return actualOffset + adjTop - startY; }
// Time budget helper. Injected clock keeps it testable.
static inline bool ls_time_ok(double elapsedSeconds) { return elapsedSeconds >= 0 && elapsedSeconds < LS_MAX_SECONDS; }
#endif
