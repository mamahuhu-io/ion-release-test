/* Narrow libssh2 bridge. All session/channel calls belong to one worker. */
#define WIN32_LEAN_AND_MEAN
#include <winsock2.h>
#include <windows.h>
#define LIBSSH2_STATIC
#include <libssh2.h>
#include <libssh2_sftp.h>
#include <stdlib.h>
#define API __declspec(dllexport)
static INIT_ONCE once = INIT_ONCE_STATIC_INIT;
static int initialized = -1;
static volatile LONG active = 0;
API int ion_ssh_active(void) { return InterlockedCompareExchange(&active,0,0); }
API int ion_ssh_prompt_size(void) { return sizeof(LIBSSH2_USERAUTH_KBDINT_PROMPT); }
API int ion_ssh_response_size(void) { return sizeof(LIBSSH2_USERAUTH_KBDINT_RESPONSE); }
static BOOL CALLBACK initialize(PINIT_ONCE p, PVOID a, PVOID *c) { (void)p;(void)a;(void)c; initialized = libssh2_init(0); return TRUE; }
API void *ion_ssh_new(void) { InitOnceExecuteOnce(&once, initialize, NULL, NULL); if(initialized) return NULL; LIBSSH2_SESSION *s = libssh2_session_init(); if(s) { InterlockedIncrement(&active); libssh2_session_set_blocking(s, 0); libssh2_session_set_timeout(s, 1000); } return s; }
API void *ion_ssh_alloc(size_t n) { return calloc(1, n); }
API void ion_ssh_callbacks(LIBSSH2_SESSION *s, void *send, void *recv) { libssh2_session_callback_set2(s, LIBSSH2_CALLBACK_SEND, (libssh2_cb_generic *)send); libssh2_session_callback_set2(s, LIBSSH2_CALLBACK_RECV, (libssh2_cb_generic *)recv); }
API int ion_ssh_preference(LIBSSH2_SESSION *s, int kind, const char *list) { return libssh2_session_method_pref(s,kind,list); }
API int ion_ssh_handshake(LIBSSH2_SESSION *s, uintptr_t sock) { return libssh2_session_handshake(s,(libssh2_socket_t)sock); }
API int ion_ssh_errno(LIBSSH2_SESSION *s) { return libssh2_session_last_errno(s); }
API const char *ion_ssh_methods(LIBSSH2_SESSION *s,int kind) { return libssh2_session_methods(s,kind); }
API const char *ion_ssh_hostkey(LIBSSH2_SESSION *s,size_t *n,int *type) { return libssh2_session_hostkey(s,n,type); }
API char *ion_ssh_auth_list(LIBSSH2_SESSION *s,const char *u,unsigned int n) { return libssh2_userauth_list(s,u,n); }
API int ion_ssh_password(LIBSSH2_SESSION *s,const char *u,unsigned int un,const char *p,unsigned int pn) { return libssh2_userauth_password_ex(s,u,un,p,pn,NULL); }
API int ion_ssh_key(LIBSSH2_SESSION *s,const char *u,size_t un,const char *key,size_t n,const char *pass) { return libssh2_userauth_publickey_frommemory(s,u,un,NULL,0,key,n,pass); }
API int ion_ssh_keyboard(LIBSSH2_SESSION *s,const char *u,unsigned int un,LIBSSH2_USERAUTH_KBDINT_RESPONSE_FUNC((*callback))) { return libssh2_userauth_keyboard_interactive_ex(s,u,un,callback); }
API int ion_ssh_publickey(LIBSSH2_SESSION *s,const char *u,const unsigned char *key,size_t n,LIBSSH2_USERAUTH_PUBLICKEY_SIGN_FUNC((*callback))) { return libssh2_userauth_publickey(s,u,key,n,callback,NULL); }
API LIBSSH2_CHANNEL *ion_ssh_channel(LIBSSH2_SESSION *s) { return libssh2_channel_open_session(s); }
API LIBSSH2_CHANNEL *ion_ssh_forward(LIBSSH2_SESSION *s,const char *host,int port) { return libssh2_channel_direct_tcpip_ex(s,host,port,"127.0.0.1",0); }
API int ion_ssh_pty(LIBSSH2_CHANNEL *c,int cols,int rows) { return libssh2_channel_request_pty_ex(c,"xterm-256color",14,NULL,0,cols,rows,0,0); }
API int ion_ssh_exec(LIBSSH2_CHANNEL *c,const char *command) { return libssh2_channel_exec(c,command); }
API int ion_ssh_channel_free(LIBSSH2_CHANNEL *c) { return libssh2_channel_free(c); }
API int ion_ssh_shell(LIBSSH2_CHANNEL *c) { return libssh2_channel_shell(c); }
API int ion_ssh_resize(LIBSSH2_CHANNEL *c,int cols,int rows) { return libssh2_channel_request_pty_size_ex(c,cols,rows,0,0); }
API intptr_t ion_ssh_read(LIBSSH2_CHANNEL *c,int stream,char *bytes,size_t n) { return libssh2_channel_read_ex(c,stream,bytes,n); }
API intptr_t ion_ssh_write(LIBSSH2_CHANNEL *c,const char *bytes,size_t n) { return libssh2_channel_write_ex(c,0,bytes,n); }
API int ion_ssh_eof(LIBSSH2_CHANNEL *c) { return libssh2_channel_eof(c); }
API int ion_ssh_exit(LIBSSH2_CHANNEL *c) { return libssh2_channel_get_exit_status(c); }
API int ion_ssh_free(LIBSSH2_SESSION *s) { libssh2_session_set_blocking(s,1); libssh2_session_set_timeout(s,100); int rc = libssh2_session_free(s); if(!rc) InterlockedDecrement(&active); return rc; }
/* Pinned 1.11.1 internal packet API: drain only keepalive global replies.
   The worker issues no other global requests. Re-audit when upgrading libssh2. */
extern int _libssh2_packet_ask(LIBSSH2_SESSION *, unsigned char, unsigned char **,
                             size_t *, int, const unsigned char *, size_t);
API void ion_ssh_alive_config(LIBSSH2_SESSION *s, unsigned int seconds) { libssh2_keepalive_config(s,1,seconds); }
API int ion_ssh_alive(LIBSSH2_SESSION *s) {
    for(unsigned char type=81;type<=82;type++) {
        for(int i=0;i<64;i++) { unsigned char *data=NULL;size_t n=0;if(_libssh2_packet_ask(s,type,&data,&n,0,NULL,0)) break;libssh2_free(s,data); }
    }
    int seconds=0;return libssh2_keepalive_send(s,&seconds);
}
API void ion_ssh_mem_free(void *p) { free(p); }

/* Fixed-width owned ABI; do not marshal platform-sized libssh2 attributes. */
typedef struct { uint64_t size, mtime; uint32_t permissions, flags; } ion_sftp_attrs;
static volatile LONG sftp_active=0, sftp_handles=0;
API int ion_sftp_active(void) { return InterlockedCompareExchange(&sftp_active,0,0); }
API int ion_sftp_handles(void) { return InterlockedCompareExchange(&sftp_handles,0,0); }
API int ion_sftp_attrs_size(void) { return sizeof(ion_sftp_attrs); }
API LIBSSH2_SFTP *ion_sftp_init(LIBSSH2_SESSION *s) { LIBSSH2_SFTP *p=libssh2_sftp_init(s);if(p) InterlockedIncrement(&sftp_active);return p; }
API int ion_sftp_shutdown(LIBSSH2_SFTP *s) { int rc=libssh2_sftp_shutdown(s);if(rc!=LIBSSH2_ERROR_EAGAIN) InterlockedDecrement(&sftp_active);return rc; }
API unsigned long ion_sftp_error(LIBSSH2_SFTP *s) { return libssh2_sftp_last_error(s); }
API int ion_sftp_realpath(LIBSSH2_SFTP *s,const char *path,unsigned int n,char *out,unsigned int cap) { return libssh2_sftp_symlink_ex(s,path,n,out,cap,LIBSSH2_SFTP_REALPATH); }
API LIBSSH2_SFTP_HANDLE *ion_sftp_opendir(LIBSSH2_SFTP *s,const char *path,unsigned int n) { LIBSSH2_SFTP_HANDLE *h=libssh2_sftp_open_ex(s,path,n,0,0,LIBSSH2_SFTP_OPENDIR);if(h) InterlockedIncrement(&sftp_handles);return h; }
API int ion_sftp_readdir(LIBSSH2_SFTP_HANDLE *h,char *out,size_t cap,ion_sftp_attrs *out_attrs) {
    LIBSSH2_SFTP_ATTRIBUTES a={0}; int rc=libssh2_sftp_readdir_ex(h,out,cap,NULL,0,&a);
    out_attrs->size=a.filesize;out_attrs->mtime=a.mtime;out_attrs->permissions=(uint32_t)a.permissions;out_attrs->flags=(uint32_t)a.flags;return rc;
}
API int ion_sftp_close(LIBSSH2_SFTP_HANDLE *h) { int rc=libssh2_sftp_close_handle(h);if(rc!=LIBSSH2_ERROR_EAGAIN) InterlockedDecrement(&sftp_handles);return rc; }

static void attrs_copy(ion_sftp_attrs *o,LIBSSH2_SFTP_ATTRIBUTES *a) { o->size=a->filesize;o->mtime=a->mtime;o->permissions=(uint32_t)a->permissions;o->flags=(uint32_t)a->flags; }
API LIBSSH2_SFTP_HANDLE *ion_sftp_file(LIBSSH2_SFTP *s,const char *path,unsigned int n,int create) {
    unsigned long flags=create==1?(LIBSSH2_FXF_READ|LIBSSH2_FXF_WRITE|LIBSSH2_FXF_CREAT|LIBSSH2_FXF_EXCL):(create==2?(LIBSSH2_FXF_READ|LIBSSH2_FXF_WRITE):LIBSSH2_FXF_READ);
    LIBSSH2_SFTP_HANDLE *h=libssh2_sftp_open_ex(s,path,n,flags,0600,LIBSSH2_SFTP_OPENFILE);if(h) InterlockedIncrement(&sftp_handles);return h;
}
API int ion_sftp_lstat(LIBSSH2_SFTP *s,const char *path,unsigned int n,ion_sftp_attrs *o) { LIBSSH2_SFTP_ATTRIBUTES a={0};int rc=libssh2_sftp_stat_ex(s,path,n,LIBSSH2_SFTP_LSTAT,&a);attrs_copy(o,&a);return rc; }
API int ion_sftp_fstat(LIBSSH2_SFTP_HANDLE *h,ion_sftp_attrs *o) { LIBSSH2_SFTP_ATTRIBUTES a={0};int rc=libssh2_sftp_fstat(h,&a);attrs_copy(o,&a);return rc; }
API intptr_t ion_sftp_read(LIBSSH2_SFTP_HANDLE *h,char *p,size_t n) { return libssh2_sftp_read(h,p,n); }
API intptr_t ion_sftp_write(LIBSSH2_SFTP_HANDLE *h,const char *p,size_t n) { return libssh2_sftp_write(h,p,n); }
API void ion_sftp_rewind(LIBSSH2_SFTP_HANDLE *h) { libssh2_sftp_seek64(h,0); }
/* flags=0 requests standard no-overwrite rename; never POSIX overwrite fallback. */
API int ion_sftp_commit(LIBSSH2_SFTP *s,const char *src,unsigned int sn,const char *dst,unsigned int dn) { return libssh2_sftp_rename_ex(s,src,sn,dst,dn,0); }

API int ion_sftp_mkdir(LIBSSH2_SFTP *s,const char *path,unsigned int n) { return libssh2_sftp_mkdir_ex(s,path,n,0700); }

API void ion_sftp_seek(LIBSSH2_SFTP_HANDLE *h,uint64_t offset) { libssh2_sftp_seek64(h,offset); }
/* Explicit user-approved atomic replacement; unsupported servers fail without unlink fallback. */
API int ion_sftp_replace(LIBSSH2_SFTP *s,const char *src,unsigned int sn,const char *dst,unsigned int dn) { return libssh2_sftp_posix_rename_ex(s,src,sn,dst,dn); }
API int ion_sftp_unlink(LIBSSH2_SFTP *s,const char *path,unsigned int n) { return libssh2_sftp_unlink_ex(s,path,n); }
API int ion_sftp_rmdir(LIBSSH2_SFTP *s,const char *path,unsigned int n) { return libssh2_sftp_rmdir_ex(s,path,n); }
