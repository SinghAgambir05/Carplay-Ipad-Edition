// Lets the core sources compile on Linux, where Apple's CommonCrypto does not exist.
#include <openssl/hmac.h>
#include <openssl/sha.h>
#include <stdint.h>
typedef SHA512_CTX CC_SHA512_CTX;
typedef uint32_t CC_LONG;
typedef uint32_t CCHmacAlgorithm;
enum { kCCHmacAlgSHA512 = 4 };
static inline int CC_SHA512_Init(CC_SHA512_CTX *c) { return SHA512_Init(c); }
static inline int CC_SHA512_Update(CC_SHA512_CTX *c, const void *d, CC_LONG n) { return SHA512_Update(c, d, n); }
static inline int CC_SHA512_Final(unsigned char *o, CC_SHA512_CTX *c) { return SHA512_Final(o, c); }
static inline void CCHmac(CCHmacAlgorithm a, const void *k, size_t kn, const void *d, size_t dn, void *o) {
    unsigned int n = 64;
    HMAC(EVP_sha512(), k, (int)kn, (const unsigned char *)d, dn, (unsigned char *)o, &n);
}
