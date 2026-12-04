#include "item_key.h"
#include <assert.h>
#include <string.h>
int main(void){
    assert(!mirsa_retained_item_key_valid(0));
    assert(!mirsa_retained_item_key_valid(""));
    assert(mirsa_retained_item_key_valid("commit.1"));
    assert(mirsa_retained_item_key_valid("issued.credential.123"));
    assert(!mirsa_retained_item_key_valid("commit.1/../"));
    assert(!mirsa_retained_item_key_valid("commit.1\n"));
    char key[129];memset(key,'a',127);key[127]=0;
    assert(mirsa_retained_item_key_valid(key));key[127]='a';key[128]=0;
    assert(!mirsa_retained_item_key_valid(key));
    return 0;
}
