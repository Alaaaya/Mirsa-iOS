#ifndef MIRSA_KEYBOARD_ROW_GEOMETRY_H
#define MIRSA_KEYBOARD_ROW_GEOMETRY_H
// Shared production row geometry. UIKit owns the outer accessory placement.
typedef struct { double x,y,width,height; } KBRowRect;
typedef struct { KBRowRect tools,emoji; } KBRowsGeometry;
static inline double KBRowsHeight(double rowHeight,int twoRows){return (twoRows?2:1)*(rowHeight+4);}
static inline KBRowsGeometry KBRowsMake(double x,double y,double width,double height,double rowHeight,int twoRows){
    double w=width>12?width-12:0;
    double bottom=y+height;
    KBRowsGeometry rows={{x+6,bottom-rowHeight,w,rowHeight},{x+6,bottom-rowHeight,w,0}};
    if(twoRows)rows.emoji=(KBRowRect){x+6,bottom-2*rowHeight-4,w,rowHeight};
    return rows;
}
#endif
