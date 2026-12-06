#include "../src/Gate.h"
#include <assert.h>
#include <dlfcn.h>
#include <stdio.h>
#include <string.h>
static int authorized, records, violations, reads;
int fixture_authorized(void) { return authorized; }
void fixture_record(int auth,int read_ok) { records++; violations+=!auth; reads+=read_ok; }
static bool load(void *path) { return dlopen((const char *)path,RTLD_NOW|RTLD_LOCAL)!=NULL; }
int main(int argc,char **argv) {
 assert(argc==3);
 MGate gate={0};
 if(strcmp(argv[1],"eager")==0) {
  assert(records==1 && violations==1 && reads==1);
  puts("eager constructor read before main detected PASS"); return 0;
 }
 assert(records==0);
 bool allow=strcmp(argv[1],"allow")==0;
 assert(mg_decide(&gate,allow)); authorized=allow;
 bool loaded=mg_load(&gate,load,argv[2]);
 assert(loaded==allow && violations==0);
 assert(records==(allow?1:0) && reads==(allow?1:0));
 puts(allow?"deferred constructor after authorization PASS":"denied never loads PASS");
}
