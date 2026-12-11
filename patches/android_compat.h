#ifndef WCC_ANDROID_COMPAT_H
#define WCC_ANDROID_COMPAT_H
/*
 * Bionic has no program_invocation_short_name / program_invocation_name
 * (glibc extensions). Map them onto getprogname(), which Bionic does have.
 * Force-included via -include on the elfutils and wsh builds.
 */
#include <stdlib.h>
#ifdef __ANDROID__
#ifndef program_invocation_short_name
#define program_invocation_short_name ((char *)getprogname())
#endif
#ifndef program_invocation_name
#define program_invocation_name ((char *)getprogname())
#endif
#endif
#endif /* WCC_ANDROID_COMPAT_H */
