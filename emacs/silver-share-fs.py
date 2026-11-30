"""Read Silver's live editor-share registry using Linux directory FDs and flock."""
import base64
import contextlib
import fcntl
import json
import os
import re
import stat
import sys

FLAGS = os.O_RDONLY | os.O_CLOEXEC | os.O_NOFOLLOW | os.O_NONBLOCK
UID = os.geteuid()
LIMIT = 16 * 1024


@contextlib.contextmanager
def opened(name, parent=None, directory=False):
    fd = os.open(name, FLAGS | (os.O_DIRECTORY if directory else 0), dir_fd=parent)
    try:
        yield fd
    finally:
        os.close(fd)


def require(condition):
    if not condition:
        raise ValueError("Unsafe Silver share registry or record")


def runtime():
    base = (os.getenv("XDG_RUNTIME_DIR") or os.getenv("XDG_STATE_HOME")
            or os.path.expanduser("~/.local/state"))
    current = os.path.join(base, "silver")
    legacy = os.path.join(base, "hardcaml-workbench")
    if os.path.lexists(current) and os.path.lexists(legacy):
        raise ValueError("Conflicting Silver state directories")
    return legacy if os.path.lexists(legacy) else current


@contextlib.contextmanager
def registry(directory):
    parts = [part for part in directory.split("/") if part]
    require(os.path.isabs(directory) and len(os.fsencode(directory)) <= 4096
            and 0 < len(parts) <= 64 and not {".", ".."}.intersection(parts))
    with contextlib.ExitStack() as stack:
        parent = None
        for index, name in enumerate(["/"] + parts + ["editor-shares", "v1"]):
            parent = stack.enter_context(opened(name, parent, directory=True))
            st = os.fstat(parent)
            mode = stat.S_IMODE(st.st_mode)
            if index >= len(parts):
                require(st.st_uid == UID and mode == 0o700)
            else:
                require(st.st_uid in (0, UID) and
                        (not mode & 0o022 or (st.st_uid == 0 and mode & 0o1000)))
        yield parent


def inode(st):
    return [st.st_dev, st.st_ino]


def checked(fd):
    st = os.fstat(fd)
    require(stat.S_ISREG(st.st_mode) and st.st_uid == UID
            and stat.S_IMODE(st.st_mode) == 0o600 and st.st_nlink == 1
            and st.st_size <= LIMIT)
    return st


def locked(fd):
    try:
        fcntl.flock(fd, fcntl.LOCK_SH | fcntl.LOCK_NB)
    except BlockingIOError:
        return True
    return False


def publication(directory, reg, name):
    with opened(name, reg) as fd:
        st = checked(fd)
        if not locked(fd):
            return None
        body = bytearray()
        while len(body) <= LIMIT:
            chunk = os.read(fd, LIMIT + 1 - len(body))
            if not chunk:
                break
            body.extend(chunk)
        require(len(body) <= LIMIT)
        with registry(directory) as current:
            if inode(os.fstat(current)) != inode(os.fstat(reg)):
                return None
            with opened(name, current) as named:
                latest = checked(named)
                if (inode(latest) != inode(st) or latest.st_ctime_ns != st.st_ctime_ns
                        or not locked(fd)):
                    return None
        return dict(id=name[:-5], directory=directory, registry=inode(os.fstat(reg)),
                    inode=inode(st), ctime=str(st.st_ctime_ns),
                    body=base64.b64encode(body).decode("ascii"))


def discover():
    directory = runtime()
    publications = []
    try:
        with registry(directory) as reg:
            names = []
            with os.scandir(reg) as entries:
                for entry in entries:
                    require(len(names) < 256)
                    names.append(entry.name)
            for name in sorted(names):
                if re.fullmatch(r"[0-9a-f]{32}\.sexp", name):
                    try:
                        offer = publication(directory, reg, name)
                        if offer is not None:
                            publications.append(offer)
                    except (OSError, ValueError):
                        continue
    except FileNotFoundError:
        pass
    return publications


if __name__ == "__main__":
    try:
        print(json.dumps(discover()))
    except (OSError, ValueError) as error:
        sys.exit(str(error))
