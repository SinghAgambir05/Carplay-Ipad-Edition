#include <openssl/hmac.h>
#include <openssl/sha.h>
#include <stdint.h>
typedef uint32_t CC_LONG;
typedef uint32_t CCHmacAlgorithm;
enum { kCCHmacAlgSHA512 = 4 };
#define CC_SHA1_DIGEST_LENGTH 20
#define CC_SHA256_DIGEST_LENGTH 32
#define CC_SHA512_DIGEST_LENGTH 64
static inline unsigned char *CC_SHA1(const void *d, CC_LONG n, unsigned char *o){ return SHA1(d,n,o); }
static inline unsigned char *CC_SHA256(const void *d, CC_LONG n, unsigned char *o){ return SHA256(d,n,o); }
static inline unsigned char *CC_SHA512(const void *d, CC_LONG n, unsigned char *o){ return SHA512(d,n,o); }
static inline void CCHmac(CCHmacAlgorithm a, const void *k, size_t kn, const void *d, size_t dn, void *o){
    unsigned int n=64; HMAC(EVP_sha512(), k,(int)kn,(const unsigned char*)d,dn,(unsigned char*)o,&n);
}
