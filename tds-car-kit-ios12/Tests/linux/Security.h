#include <stdint.h>
#include <stdlib.h>
typedef int OSStatus;
typedef const void *SecRandomRef;
static const SecRandomRef kSecRandomDefault = 0;
enum { errSecSuccess = 0 };
// Test-only: real builds use Apple Security.framework.
static inline int SecRandomCopyBytes(SecRandomRef r, size_t n, void *bytes){
    unsigned char *b = (unsigned char*)bytes; for(size_t i=0;i<n;i++) b[i]=(unsigned char)(random()&0xff); return 0;
}
