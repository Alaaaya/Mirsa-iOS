#ifndef MIRSA_RETAINED_ITEM_KEY_H
#define MIRSA_RETAINED_ITEM_KEY_H
/* Portable item-only gate; never call a broad Keychain query on failure. */
static int mirsa_retained_item_key_valid(const char *key) {
    if (!key || !*key) return 0;
    unsigned n=0;
    for (; key[n]; n++) {
        unsigned char c=(unsigned char)key[n];
        if(n>=127 || !((c>='a'&&c<='z') || (c>='0'&&c<='9') || c=='.')) return 0;
    }
    return 1;
}
#endif
