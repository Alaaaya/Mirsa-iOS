#ifndef MIRSA_KEYBOARD_GEOMETRY_H
#define MIRSA_KEYBOARD_GEOMETRY_H
// All rectangles must already be in the bar's own UIWindow coordinates.
// UIKit owns the accessory frame; move its visible rows to the reported keyboard edge.
static inline CGFloat KBFlushShift(CGRect keyboard,CGRect bar,CGRect windowBounds){
    if(CGRectIsNull(keyboard)||CGRectIsEmpty(keyboard)||CGRectIsEmpty(bar))return 0;
    if(!isfinite(keyboard.origin.x)||!isfinite(keyboard.origin.y)||
       !isfinite(keyboard.size.width)||!isfinite(keyboard.size.height))return 0;
    if(CGRectGetMinY(keyboard)>=CGRectGetMaxY(windowBounds)||
       CGRectGetMaxY(keyboard)<=CGRectGetMinY(windowBounds))return 0;
    if(CGRectGetMinX(keyboard)>=CGRectGetMaxX(windowBounds)||
       CGRectGetMaxX(keyboard)<=CGRectGetMinX(windowBounds))return 0;
    return CGRectGetMinY(keyboard)-CGRectGetMaxY(bar);
}
#endif
