#define _GNU_SOURCE
#include <sys/socket.h>
#include <fcntl.h>
#include <unistd.h>
#include <caml/mlvalues.h>
#include <caml/alloc.h>
#include <caml/memory.h>
#include <caml/fail.h>
#include <caml/unixsupport.h>

CAMLprim value agentctl_peer_uid(value fd_v) {
  CAMLparam1(fd_v);
  int fd = Int_val(fd_v);
  struct ucred cred;
  socklen_t len = sizeof(cred);
  if (getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &cred, &len) != 0) {
    caml_raise_sys_error(caml_copy_string("SO_PEERCRED failed"));
  }
  CAMLreturn(Val_int(cred.uid));
}

/* Open a regular path for reading without following a final symlink, O_CLOEXEC.
   Used by controller-side readers on paths produced by session-UID processes. */
CAMLprim value agentctl_open_nofollow(value path_v) {
  CAMLparam1(path_v);
  int fd = open(String_val(path_v), O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
  if (fd < 0) {
    uerror("open", path_v);
  }
  CAMLreturn(Val_int(fd));
}
