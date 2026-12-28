# Notes for implementers

Advice for whoever writes a binding. It requires nothing: what must hold is in
the specification ([`README.md`](README.md), [`packages.md`](packages.md),
[`rules.md`](rules.md)), worded for every language. Here is how the bindings
we know do it, by language and platform.

## Reading files safely (§13.3, "Files read")

What must hold: every file read is a regular file, no link is followed at its
last name, nothing blocks, and what is checked is the file that is then read.

### Opening a file

On Unix: `lstat` the path (the type and the device and inode expected), `open` it with `O_RDONLY | O_NOFOLLOW | O_NONBLOCK` (and `O_NOCTTY`), `fstat` the handle, and require a regular file with the same device and inode; then read at most the limit plus one byte from the handle. A platform whose API has no `O_NOFOLLOW` (OCaml's `Unix`) opens with `O_RDONLY | O_NONBLOCK` after the `lstat`, and relies on the comparison: a link put in the file's place between the two is followed by the `open`, but the file it opens has another device or inode than the one `lstat` saw, so it is refused. On Windows: `CreateFile` with `FILE_FLAG_OPEN_REPARSE_POINT` (so a link is opened, not followed), then `GetFileType` (`FILE_TYPE_DISK`) and `GetFileInformationByHandle` (not a reparse point, not a directory; the same volume serial and file index as the path's). Where the platform's API gives only the file index, without the volume serial, comparing the index alone is acceptable, and the binding documents it. A platform that can't open without blocking or can't ask an open handle for its type (the JVM's standard library) checks the path's type without following links just before it opens, and documents the race that is left: a file swapped for a FIFO between the check and the open can block the build.

### Walking down a path

By handle, on Unix: `openat` each directory name in the handle of the one before with `O_RDONLY | O_DIRECTORY | O_NOFOLLOW` (`O_PATH` on Linux suffices), and the file in the last one as below; Rust, Go, Python, Swift and Zig have `openat` or its equivalent, and the JVM's `SecureDirectoryStream` does the same. Node and OCaml's `Unix` have no `openat`: on Linux they read the opened file's real path from `/proc/self/fd/N` (`readlink`) and compare it with the path checked; on macOS (and Windows, for Node) there is no such check, and the binding documents the gap: a directory on the path swapped for a link between the walk and the open can still be followed there (the file opened is still checked to be a regular file, as above).
