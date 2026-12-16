#define _GNU_SOURCE
#include <caml/mlvalues.h>
#include <caml/unixsupport.h>
#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

/* Pin every parent directory: a concurrent rename or symlink replacement cannot
   redirect a retained FPGA read outside the directory just opened. */
CAMLprim value silver_fpga_open_regular(value root, value components)
{
  const char *op = "open retained FPGA file";
  caml_unix_check_path(root, op);
  for (value rest = components; rest != Val_emptylist; rest = Field(rest, 1)) {
    value part = Field(rest, 0);
    caml_unix_check_path(part, op);
    const char *name = String_val(part);
    if (!*name || strchr(name, '/') || !strcmp(name, ".") || !strcmp(name, "..")) {
      errno = EINVAL;
      caml_uerror(op, part);
    }
  }
  int flags = O_NOFOLLOW | O_CLOEXEC | O_RDONLY;
  int fd = open(String_val(root), flags | O_DIRECTORY);
  if (fd == -1) caml_uerror(op, root);
  for (value rest = components; rest != Val_emptylist; rest = Field(rest, 1)) {
    value part = Field(rest, 0);
    int child_flags = Field(rest, 1) == Val_emptylist ? O_NONBLOCK | O_NOCTTY : O_DIRECTORY;
    struct stat before, after;
    int saved = 0;
    int child = -1;
    if (fstatat(fd, String_val(part), &before, AT_SYMLINK_NOFOLLOW) == -1)
      saved = errno;
    else if ((child_flags == O_DIRECTORY && !S_ISDIR(before.st_mode)) ||
             (child_flags != O_DIRECTORY && !S_ISREG(before.st_mode)))
      saved = EINVAL;
    else {
      child = openat(fd, String_val(part), flags | child_flags);
      if (child == -1 || fstat(child, &after) == -1) saved = errno;
      else if (before.st_dev != after.st_dev || before.st_ino != after.st_ino ||
               (child_flags != O_DIRECTORY && !S_ISREG(after.st_mode)))
        saved = EAGAIN;
    }
    close(fd);
    if (saved) {
      if (child != -1) close(child);
      errno = saved;
      caml_uerror(op, part);
    }
    fd = child;
  }
  return Val_int(fd);
}
