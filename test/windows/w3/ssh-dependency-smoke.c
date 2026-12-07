/* Offline dependency loading/algorithm evidence, not a connection test. */
#include <stdio.h>
#include <string.h>
#include <libssh2.h>
#include <openssl/crypto.h>
int main(void) {
    if (libssh2_init(0)) return 1;
    printf("libssh2=%s\nopenssl=%s\n", libssh2_version(0), OpenSSL_version(OPENSSL_VERSION));
    LIBSSH2_SESSION *s = libssh2_session_init();
    if (!s) return 2;
    int methods[] = {LIBSSH2_METHOD_KEX, LIBSSH2_METHOD_HOSTKEY, LIBSSH2_METHOD_CRYPT_CS, LIBSSH2_METHOD_MAC_CS};
    for (unsigned int m = 0; m < sizeof(methods)/sizeof(methods[0]); m++) {
        const char **algs = NULL;
        int count = libssh2_session_supported_algs(s, methods[m], &algs);
        if (count <= 0) return 3;
        printf("method[%d]=", methods[m]);
        for (int i = 0; i < count; i++) {
            printf("%s%s", i ? "," : "", algs[i]);
            if (!strcmp(algs[i], "hmac-md5") || !strcmp(algs[i], "hmac-md5-96") || !strcmp(algs[i], "3des-cbc") || !strcmp(algs[i], "blowfish-cbc") || !strcmp(algs[i], "arcfour") || !strcmp(algs[i], "cast128-cbc") || !strcmp(algs[i], "ssh-dss")) return 4;
        }
        puts(""); libssh2_free(s, (void *)algs);
    }
    libssh2_session_free(s); libssh2_exit();
    puts("PASS dependency initialization and deprecated-algorithm exclusions (offline)");
    return 0;
}
