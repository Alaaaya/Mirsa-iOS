#!/usr/bin/env python3
"""Execute the exact production edge arithmetic without UIKit or a simulator."""
import pathlib, subprocess, tempfile, unittest
ROOT=pathlib.Path(__file__).resolve().parent
class GeometryTests(unittest.TestCase):
 def test_production_frame_math(self):
  shim=r'''
#include <assert.h>
#include <math.h>
#include <stdio.h>
typedef double CGFloat;
typedef struct {CGFloat x,y;} CGPoint;
typedef struct {CGFloat width,height;} CGSize;
typedef struct {CGPoint origin;CGSize size;} CGRect;
#define CGRectNull ((CGRect){{INFINITY,INFINITY},{0,0}})
static CGRect R(double x,double y,double w,double h){return (CGRect){{x,y},{w,h}};}
static int CGRectIsNull(CGRect r){return isinf(r.origin.x);}
static int CGRectIsEmpty(CGRect r){return r.size.width<=0||r.size.height<=0;}
static double CGRectGetMinX(CGRect r){return r.origin.x;}
static double CGRectGetMinY(CGRect r){return r.origin.y;}
static double CGRectGetMaxX(CGRect r){return r.origin.x+r.size.width;}
static double CGRectGetMaxY(CGRect r){return r.origin.y+r.size.height;}
#include "Geometry.h"
static void edge(CGRect keyboard,CGRect bar,CGRect bounds,double expected){
 double shift=KBFlushShift(keyboard,bar,bounds);
 assert(fabs(shift-expected)<0.000001);
 assert(fabs(CGRectGetMaxY(bar)+shift-CGRectGetMinY(keyboard))<0.000001);
}
int main(void){
 CGRect w=R(0,0,430,932);
 edge(R(0,600,430,332),R(0,472,430,48),w,80); // single row, gap
 edge(R(0,600,430,332),R(0,424,430,96),w,80); // two rows, same gap
 edge(R(0,550,430,382),R(0,502,430,48),w,0); // predictive expanded, already aligned
 edge(R(0,550,430,382),R(0,504,430,96),w,-50); // predictive changed
 edge(R(0,600,430,332),R(0,600,430,96),w,-96); // no includes-accessory guess
 // A screen keyboard y=600 in a window translated to screen y=100 is y=500.
 edge(R(-20,500,430,332),R(0,372,390,48),R(0,0,390,832),80);
 // Nonzero bounds origin remains in the same coordinate system.
 edge(R(10,640,430,332),R(10,512,430,48),R(10,40,430,932),80);
 edge(R(0,220,932,210),R(0,124,932,96),R(0,0,932,430),0); // landscape
 edge(R(0,180,932,250),R(0,84,932,96),R(0,0,932,430),0);
 assert(KBFlushShift(CGRectNull,R(0,400,430,48),w)==0);
 assert(KBFlushShift(R(0,932,430,300),R(0,400,430,48),w)==0); // hidden
 assert(KBFlushShift(R(0,-300,430,300),R(0,400,430,48),w)==0);
 assert(KBFlushShift(R(430,600,300,332),R(0,400,430,48),w)==0);
 assert(KBFlushShift(R(0,600,0,332),R(0,400,430,48),w)==0);
 assert(KBFlushShift(R(0,NAN,430,332),R(0,400,430,48),w)==0);
 puts("15 exact production geometry cases passed (not UIKit/device proof)");
}
'''
  with tempfile.TemporaryDirectory() as directory:
   p=pathlib.Path(directory);(p/'test.c').write_text(shim)
   subprocess.run(['cc','-std=c11','-Wall','-Wextra','-Werror','-I',str(ROOT),str(p/'test.c'),'-o',str(p/'test'),'-lm'],check=True)
   subprocess.run([str(p/'test')],check=True)
 def test_window_conversion_and_privacy(self):
  source=(ROOT/'KeyboardBar.m').read_text()
  self.assertIn('fromCoordinateSpace:w.screen.coordinateSpace',source)
  self.assertIn('[self convertRect:self.bounds toView:w]',source)
  self.assertIn('KBFlushShift(keyboard,bar,w.bounds)',source)
  self.assertNotIn('KBKeyboardTargetTop',source)
  logs=[line.strip() for line in source.splitlines() if 'os_log_debug(' in line]
  self.assertEqual(len(logs),1)
  self.assertIn('keyboard=%{public}@ bar=%{public}@ windowBounds=%{public}@',logs[0])
  self.assertLess(source.index('if(compact!=_compact)'),source.index('shift=KBFlushShift('))
if __name__=='__main__':unittest.main(verbosity=2)
