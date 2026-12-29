#ifndef MC_SECP256K1_SHIM_H
#define MC_SECP256K1_SHIM_H
#include <string.h>
#include "../vendor/include/secp256k1.h"
#include "../vendor/include/secp256k1_ecdh.h"
#include "../vendor/include/secp256k1_extrakeys.h"
#include "../vendor/include/secp256k1_schnorrsig.h"

static inline int mc_ecdh_hash_x(unsigned char *output, const unsigned char *x, const unsigned char *y, void *data) {
    (void)y; (void)data;
    memcpy(output, x, 32);
    return 1;
}

static inline int mc_ecdh_x(const secp256k1_context *ctx, unsigned char *out32, const secp256k1_pubkey *pubkey, const unsigned char *seckey) {
    return secp256k1_ecdh(ctx, out32, pubkey, seckey, mc_ecdh_hash_x, NULL);
}

/* Build metadata accessors are compiled in build_info.c so they receive the
   C target's MC_* build defines (Swift's clang importer does not inherit them). */
const char *mc_build_git_commit(void);
const char *mc_build_version_name(void);
long long mc_build_version_code(void);
#endif
