#include "../src/Gate.h"
#include <assert.h>
#include <stdio.h>
static unsigned calls;
static bool load(void *p) { (void)p; calls++; return true; }
static bool fail(void *p) { (void)p; calls++; return false; }
int main(void) {
 MGate g = {0};
 assert(!mg_load(&g,load,0) && calls==0);
 assert(mg_decide(&g,false));
 assert(!mg_decide(&g,true) && !mg_load(&g,load,0) && calls==0);
 g=(MGate){0};
 assert(mg_decide(&g,true) && mg_load(&g,load,0) && calls==1);
 assert(!mg_load(&g,load,0) && !mg_decide(&g,false) && calls==1);
 g=(MGate){0};
 assert(mg_decide(&g,true) && !mg_load(&g,fail,0) && calls==2);
 assert(!mg_load(&g,load,0) && calls==2 && g.state==MG_FAILED);
 assert(!mg_decide(0,true) && !mg_load(0,load,0));
 puts("startup gate transitions PASS");
}
