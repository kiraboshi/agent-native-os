
## Workspace mounts (spike follow-up, 2026-12-29)

Both isolation backends now mount a host directory into the guest from the same
`mounts` config (`{host, guest, mode: ro|rw}`).

- **unkernel**: `nodeFs(host)` at `guest` over 9p; `ro` is a mount-spec option
  (`{fs: nodeFs(host), readOnly: true}` — not a `nodeFs` option) and the 9p
  server returns `EROFS`; the guest sees the mount as `ro`.
- **qemu**: `-virtfs local,path=host,mount_tag=ws-<hash>,security_model=none`
  plus `,readonly=on` for `ro`; guest command
  `mount -t 9p -o trans=virtio,version=9p2000.L[,ro] ws-<hash> guest`
  (`sandbox/config.py qemu-mounts`). 9p was chosen over virtiofs because the
  Debian test VM kernel has `CONFIG_NET_9P` unset but `CONFIG_VIRTIO_FS=y`, and
  every distro kernel carries 9p; virtiofs also needs `virtiofsd` and a
  shared-memory backend for vhost-user, and the `virtiofsd --readonly` flag was
  not effective in the sandbox (writes still succeeded), while QEMU's
  `readonly=on` on `-virtfs`/`-fsdev` is enforced on the host side and returned
  `Read-only file system` in the guest.

End-to-end verification on this host (2026-12-29): Nix-built
`agent-sandbox-mount-e2e` ran 2 unkernel kernels inline (135 ms boot, 544 ms
exec, 224 MiB RSS) and 1 in worker mode (131 ms boot, 330 ms exec, 193 MiB),
plus QEMU 11.1.2 (TCG, Alpine 6.18 kernel, custom initramfs with 9p modules).
Read-only workspace: readable, write refused (`Read-only file system`), host
file unchanged. Read-write workspace: guest write appeared on the host
(`from-guest.txt`, `guest-wrote-1`). `ro-workspace-unchanged=yes
rw-workspace-written-by-guest=yes`, `MOUNT E2E OK`.
