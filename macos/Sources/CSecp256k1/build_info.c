#include "include/shim.h"

#ifndef MC_GIT_COMMIT
#define MC_GIT_COMMIT "unknown"
#endif
#ifndef MC_BUILD_VERSION_NAME
#define MC_BUILD_VERSION_NAME "1.0.0"
#endif
#ifndef MC_BUILD_VERSION_CODE
#define MC_BUILD_VERSION_CODE 1
#endif

const char *mc_build_git_commit(void) { return MC_GIT_COMMIT; }
const char *mc_build_version_name(void) { return MC_BUILD_VERSION_NAME; }
long long mc_build_version_code(void) { return (long long)MC_BUILD_VERSION_CODE; }
