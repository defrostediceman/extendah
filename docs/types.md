# Making a self-sufficient program

Most programs use the libraries of the OS they were built on. `htop` doesn't hold the code that draws on a terminal: it uses the
`ncurses` library that Fedora has. That keeps it small, and when Fedora fixes a bug in `ncurses`, `htop` has the fix too. But
another OS has other versions of those libraries, or none.

A program for `os = "any"` has everything it needs inside it. There are two ways to make one.

## A static program

The libraries become part of the program as it is built. This is the best way if the language makes it easy.

If `just new` made the extension, first delete its `usr/`, as files there win over what a `Containerfile` brings, and change its
`test` to one that fits your program.

**Go**, in `extensions/greeter/Containerfile`:

```dockerfile
FROM docker.io/library/golang:1 AS build
COPY extensions/greeter/main.go /src/
RUN CGO_ENABLED=0 go build -o /greeter /src/main.go

FROM scratch
COPY --from=build /greeter /usr/bin/greeter
```

**Rust**: build for `musl`, a C library made for this.

```dockerfile
FROM docker.io/library/rust:1 AS build
RUN rustup target add x86_64-unknown-linux-musl
COPY extensions/greeter/main.rs /
RUN rustc --target x86_64-unknown-linux-musl -O -o /greeter /main.rs

FROM scratch
COPY --from=build /greeter /usr/bin/greeter
```

**C**: `gcc -static`. The [static](../extensions/static) example does this.

## A program that brings its libraries

For one that can't be static. Put its libraries in a folder of its own, never in `/usr/lib64`, where they would replace the
OS's. Then tell the program to look there:

```dockerfile
FROM quay.io/fedora/fedora:45 AS build
RUN dnf -yq install patchelf THE-PACKAGE
RUN mkdir -p /t/usr/bin /t/usr/lib/greeter
RUN cp /usr/bin/greeter /t/usr/bin/
# each library that `ldd /usr/bin/greeter` lists, & the loader, which starts the program
RUN cp -L /lib64/libc.so.6 /lib64/ld-linux-x86-64.so.2 /t/usr/lib/greeter/
RUN patchelf --set-interpreter /usr/lib/greeter/ld-linux-x86-64.so.2 --set-rpath /usr/lib/greeter /t/usr/bin/greeter

FROM scratch
COPY --from=build /t /
```

This is for x86-64. For arm64, the loader is `/lib/ld-linux-aarch64.so.1`, and Rust's target `aarch64-unknown-linux-musl`.

A library that needs others must be told too: `patchelf --set-rpath /usr/lib/greeter` on each, but not on `libc.so.6` or the loader.
`just build` can't check that part. If you leave it out, the library gets the OS's copy, and the program may crash.

## Why it is checked

A program that uses the OS's libraries may well run on another OS, by luck. A small one built on Fedora 45 ran on Debian 12,
Debian 13 and Ubuntu 24.04, but didn't start on Alpine. Built with a newer library, it could fail on Debian too. So with `os = "any"`,
`just build` stops if a program needs a library or a loader that the extension doesn't hold, or that it wouldn't find there.

## What "any" can't promise

- **Scripts** need what runs them. Every system has `sh`. Not all have `bash` or `python3`, so `just build` lists those.
- **Other programs**: if yours runs `git` or `ip`, the machine must have it. Nothing in the file says so.
- **Libraries loaded later**: some programs look for one only when they need it, which can't be seen beforehand. Your `test`
  won't show it either if `base` has that library: try it on another OS.
- **The kernel**: a new feature may be missing on an old one. Kernel modules fit one exact kernel, so they are refused for `any`: name the OS, and set `kernel = true`.
- **The architecture** is something else: `x86-64` or `arm64`. A self-sufficient program still needs a file for each.
- `just test` merges it on `base` alone. To be sure of another OS, try it there.
