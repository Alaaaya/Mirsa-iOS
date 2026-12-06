#include <stdio.h>
#include <stdlib.h>
#include <string.h>
extern int fixture_authorized(void);
extern void fixture_record(int authorized, int read_sentinel);
__attribute__((constructor)) static void initialize(void) {
 const char *path=getenv("MIRSA_SENTINEL");
 FILE *f=path ? fopen(path,"r") : NULL;
 char data[32]={0};
 int read_ok=f && fgets(data,sizeof(data),f) && strcmp(data,"fixture-only")==0;
 if(f) fclose(f);
 fixture_record(fixture_authorized(),read_ok);
}
