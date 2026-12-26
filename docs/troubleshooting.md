# When something goes wrong

## While building

**"they replace packages the OS has"**: your package needs a newer version of something in the OS image. Use a newer image:
run `podman pull` on it, or set `base` to one.

**"these files need capabilities"**: the program needs privileges that an extension can't give. It belongs in the OS image.
Take care with a `Containerfile`: podman drops capabilities without a word, so `just build` can't tell.

**"no longer setuid"**: the program was made to run as root, whoever starts it. Many packages work without that. If yours
doesn't, and you trust the program that far, name it in a sysext: `setuid = ["/usr/bin/NAME"]`. A confext can't have one.

**"the sysext holds no such file"** or **"it isn't setuid & root's"**, for `setuid`: give the full path of the program itself, as
`just show` lists it without that setting. It must come from `packages` or `rpms/`: files in `usr/` are never setuid, and podman
takes that off those of a `Containerfile`.

**"packages & a kernel are for one architecture"**: build it on a machine of that architecture. Files, `rpms/` and a
`Containerfile` that only copies files can be built for either.

**"it isn't for any OS"**: a program in it needs the listed libraries, which come from the OS it was built on. Either say which OS that
is, or bring them: [types](types.md) shows how.

**"this is for ARCH=…, but"**: a program in it is for another CPU. Check what your build put there. `any` can hold no programs at all.

**A package can't be found**: check the name with `dnf search`. For one from another repository, use a `Containerfile`.

**Your `Containerfile`'s program isn't the one in the image**: files in `usr/` win. Delete the one that `just new` made.

**The build fails while downloading**: Fedora's mirrors are sometimes out of step with each other. Try again in a few minutes.

## While testing

**The OS image can't be found**, though `just build` worked: `just test` runs as root, whose images and logins are not yours. For an image
you built, copy it: `podman save IMAGE | sudo podman load`. For a private one: `sudo podman login`. Without `sudo`, use `run0` for both.

**"it doesn't merge"**: the lines above it are systemd's own reason. Most often its `os` is not the OS you test on.
Set `base` to an image of the right one. With `kernel = true`, `base` may have a newer kernel by now: build it again.

**"it doesn't merge, though its certificate is trusted"**: the image was signed with another key than `keys/extension.crt`
belongs to. Build and sign it again.

**"libraries that neither it nor the OS has"**: add the package that has the library. `dnf provides '*/libfoo.so.1'` finds it.

**"wrong SELinux labels"**: most often, the OS image's SELinux rules don't know the path. Use a usual one, such as `/usr/bin` or
`/usr/lib/NAME`. If `base` has rules of its own, only an extension with `packages` gets them.

**"it hasn't passed its test"**, from `just publish`: run `just test NAME` first. After a new build, test again.

**"Permission denied"** on `output/`: it was built as root. Do each step as the same user, or start again with `sudo rm -r output`.

**"this OS takes signed images only"**: only a note. Run `just sign NAME` before you use it there.

## On the machine

Start with what systemd says:

```sh
systemd-sysext status
sudo systemd-sysext refresh
journalctl -b -u systemd-sysext -u systemd-confext
```

**"Image does not match image policy"**: the machine only takes signed images, and this one isn't signed.

**"Required key not available"**, in the kernel's log: it is signed, but its certificate isn't in `/etc/verity.d`.

**"No suitable extensions found"**: its `os` or architecture isn't this machine's. `just show NAME` prints who it is for.

**The files are there, but the program isn't allowed to do something**: SELinux may be blocking it. `sudo ausearch -m avc -ts recent`,
or `journalctl -b | grep denied`, shows what.

**A service isn't running after a merge**: units that a package turns on start at the next boot. To start one now, use
`systemctl start NAME`.

**You can't install packages, or write to `/usr`**: that is normal while a sysext is merged. Run `sudo systemd-sysext unmerge`,
and `refresh` when you are done.

**You can't write to `/etc`**: that is normal while a confext is merged. `Mutable=yes` in `/etc/systemd/confext.conf` keeps
changes in a layer of their own.

## With the keys

**A `.key` file is lost**, and there is no copy: machines keep the extensions they have, but new ones need new keys. Delete `keys/`
and run `just keygen`. On each machine, put the new `extension.crt` in `/etc/verity.d/` beside the old one, under a name of its own,
and the new `registry.pub` in place of the old. Then build, test and publish every extension again.

**Someone else has a `.key` file**: do the same at once. When a machine has the new extensions, delete the old `extension.crt`
there too: until then, it takes what they sign.

## Starting again

```sh
rm -r output                          # everything that was built
podman rmi localhost/extendah-tools   # the image with the tools, to get newer ones
```
