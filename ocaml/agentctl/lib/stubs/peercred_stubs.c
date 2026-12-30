#define _GNU_SOURCE
#include <sys/socket.h>
#include <unistd.h>
#include <caml/mlvalues.h>
#include <caml/alloc.h>
#include <caml/memory.h>
#include <caml/fail.h>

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
