# Vendored libsecp256k1 (pinned)

- Project: bitcoin-core/secp256k1
- Version: 0.6.0 (tag `v0.6.0`)
- Upstream archive: https://github.com/bitcoin-core/secp256k1/archive/refs/tags/v0.6.0.tar.gz
  (downloaded via https://codeload.github.com/bitcoin-core/secp256k1/tar.gz/refs/tags/v0.6.0)
- SHA-256 of `v0.6.0.tar.gz`: `785bb98e7d6705c51c8dfa8ac3af6aa2ccfa3774714d51c0b9e28fac1146e9f1`
- License: MIT — see `COPYING` (copied verbatim from the upstream archive).

## What is vendored

Only the files required to compile the library as the `CSecp256k1` SwiftPM C target:

- `include/` — upstream public headers (verbatim)
- `src/` — upstream internal headers, `secp256k1.c`, `precomputed_ecmult.c`,
  `precomputed_ecmult_gen.c` (verbatim)
- `src/modules/{ecdh,extrakeys,schnorrsig}/main_impl.h` — compiled modules (verbatim)

The upstream configure-time `secp256k1-config.h` is not used; the build configuration is
supplied by SwiftPM `cSettings` defines in `macos/Package.swift`
(`ENABLE_MODULE_ECDH=1`, `ENABLE_MODULE_EXTRAKEYS=1`, `ENABLE_MODULE_SCHNORRSIG=1`).

Do not edit vendored files; update by re-fetching the pinned tarball and replacing `vendor/`.
