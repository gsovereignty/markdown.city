#ifndef MC_SECP256K1_SHIM_H
#define MC_SECP256K1_SHIM_H
#include <string.h>
#include "/opt/homebrew/include/secp256k1.h"
#include "/opt/homebrew/include/secp256k1_ecdh.h"
#include "/opt/homebrew/include/secp256k1_extrakeys.h"
#include "/opt/homebrew/include/secp256k1_schnorrsig.h"

static inline int mc_ecdh_hash_x(unsigned char *output, const unsigned char *x, const unsigned char *y, void *data) {
    (void)y; (void)data;
    memcpy(output, x, 32);
    return 1;
}

static inline int mc_ecdh_x(const secp256k1_context *ctx, unsigned char *out32, const secp256k1_pubkey *pubkey, const unsigned char *seckey) {
    return secp256k1_ecdh(ctx, out32, pubkey, seckey, mc_ecdh_hash_x, NULL);
}
#endif
