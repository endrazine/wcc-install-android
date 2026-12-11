#ifndef WCC_LIBINTL_STUB_H
#define WCC_LIBINTL_STUB_H
/*
 * elfutils #includes <libintl.h>, which Bionic does not provide (no gettext).
 * These no-op shims return the message id unchanged, which is all elfutils
 * needs to build and run. Dropped into $PREFIX/include so -I$PREFIX/include
 * satisfies the include.
 */
#include <stddef.h>

#define gettext(Msgid)                         ((char *)(Msgid))
#define dgettext(Domainname, Msgid)            ((char *)(Msgid))
#define dcgettext(Domainname, Msgid, Category) ((char *)(Msgid))
#define ngettext(Msgid1, Msgid2, N)            ((char *)((N) == 1 ? (Msgid1) : (Msgid2)))
#define dngettext(Dom, M1, M2, N)              ((char *)((N) == 1 ? (M1) : (M2)))
#define dcngettext(Dom, M1, M2, N, Cat)        ((char *)((N) == 1 ? (M1) : (M2)))
#define textdomain(Domainname)                 ((char *)(Domainname))
#define bindtextdomain(Domainname, Dirname)    ((char *)(Dirname))
#define bind_textdomain_codeset(Dom, Codeset)  ((char *)(Codeset))

#endif /* WCC_LIBINTL_STUB_H */
