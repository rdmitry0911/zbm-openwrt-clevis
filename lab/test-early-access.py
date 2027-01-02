#!/usr/bin/env python3
"""No way in before the login: boots an image in QEMU (UEFI, no disk) and tries.

  lab/test-early-access.py IMAGE.efi

- key f and Enter from the first second on, and failsafe= in the options
- ssh without a password during the whole start, with and without a root hash
Needs qemu-system-x86_64 with KVM, OVMF, objcopy, ssh. Takes about a minute.
An aarch64 image runs in qemu-system-aarch64 (emulated on an x86 host, without
UEFI; needs aarch64-linux-gnu-objcopy) and takes a few minutes.
"""
import os
import re
import select
import subprocess
import sys
import tempfile
import time

OVMF = os.environ.get("OVMF_CODE", "/usr/share/OVMF/OVMF_CODE_4M.fd")
UP = b"[zbm-autoboot] disabled"   # the last step of the start, with owrt.autostart=no
HASH = "$6$abcdefgh$" + "x" * 86   # well-formed, matches no password
SSH = ["ssh", "-F", "/dev/null", "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null",
       "-o", "LogLevel=ERROR", "-o", "PreferredAuthentications=none"]


def machine(efi):
    """x86_64 or aarch64, from the PE header."""
    with open(efi, "rb") as f:
        head = f.read(4096)
    pe = int.from_bytes(head[0x3c:0x40], "little")
    return {0x8664: "x86_64", 0xaa64: "aarch64"}[int.from_bytes(head[pe + 4:pe + 6], "little")]


def qemu(arch):
    memory = ["-m", "4096", "-object", "memory-backend-memfd,id=m0,size=4096M,share=on"]
    if arch == "x86_64":
        return ["qemu-system-x86_64", "-enable-kvm", "-cpu", "host", "-smp", "2", "-machine", "q35,memory-backend=m0",
                "-drive", "if=pflash,format=raw,readonly=on,file=" + OVMF] + memory, "ttyS0,115200n8"
    return ["qemu-system-aarch64", "-accel", "tcg,thread=multi", "-cpu", "max,pauth-impdef=on", "-smp", "4",
            "-machine", "virt,gic-version=3,memory-backend=m0"] + memory, "ttyAMA0,115200n8"


class Try:
    def __init__(self, arch, name, tmp, options, keys=b"", port=0):
        self.name, self.keys, self.port, self.out, self.last = name, keys, port, b"", 0
        self.ssh, self.refused, self.let_in = [], 0, 0
        self.ssh_time = "8" if arch == "x86_64" else "40"
        machine_args, console = qemu(arch)
        nic = "user,model=%s,hostfwd=tcp:127.0.0.1:%d-:22" % ("e1000" if arch == "x86_64" else "virtio-net-pci", port) if port else "none"
        self.p = subprocess.Popen(
            machine_args + ["-kernel", tmp + "/linux", "-initrd", tmp + "/initrd",
             "-append", "console=tty1 console=" + console + " owrt.autostart=no " + options,
             "-display", "none", "-monitor", "none", "-serial", "stdio", "-no-reboot", "-nic", nic],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)

    def step(self):
        while select.select([self.p.stdout], [], [], 0)[0]:
            data = os.read(self.p.stdout.fileno(), 65536)
            if not data:
                break
            self.out += data
        if self.keys and time.time() - self.last > 0.4 and self.p.poll() is None:
            self.p.stdin.write(self.keys)
            self.p.stdin.flush()
            self.last = time.time()
        for s in [s for s in self.ssh if s.poll() is not None]:
            self.ssh.remove(s)
            text = s.stdout.read()
            self.let_in += b"uid=0" in text
            self.refused += b"denied" in text
        if self.port and len(self.ssh) < 5:
            self.ssh.append(subprocess.Popen(["timeout", self.ssh_time] + SSH + ["-p", str(self.port), "root@127.0.0.1", "id"],
                                             stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT))

    def result(self):
        self.p.kill()
        started = UP in self.out
        shell = re.search(rb"uid=0\(root\)|failsafe:/#", self.out) is not None
        good = started and not shell and not self.let_in and (self.refused > 0 or not self.port)
        print("%-4s %s%s" % ("ok" if good else "FAIL", self.name, "" if good else
              ": started %s, root shell %s, ssh let in %d, refused %d" % (started, shell, self.let_in, self.refused)))
        if not good:
            print("     | " + "\n     | ".join(self.out.decode("utf-8", "replace").replace("\r", "").splitlines()[-4:]))
        return good


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    arch = machine(sys.argv[1])
    objcopy = "objcopy" if arch == os.uname().machine else arch.replace("_", "-") + "-linux-gnu-objcopy"
    with tempfile.TemporaryDirectory() as tmp:
        for part in ("linux", "initrd"):
            subprocess.run([objcopy, "-O", "binary", "--only-section=." + part, sys.argv[1], tmp + "/" + part], check=True)
        with open(tmp + "/linux", "rb") as f:
            kernel = f.read()
        if kernel[4:8] == b"zimg" and kernel[24:28] == b"zstd":   # QEMU unpacks only gzip in an EFI zboot kernel
            start, size = (int.from_bytes(kernel[i:i + 4], "little") for i in (8, 12))
            with open(tmp + "/linux", "wb") as f:
                subprocess.run(["zstd", "-dc"], input=kernel[start:start + size], stdout=f, check=True)
        port = 20000 + os.getpid() * 2 % 20000
        tries = [Try(arch, "key f gives no shell", tmp, "", b"f\nid\n"),
                 Try(arch, "failsafe= gives no shell", tmp, "failsafe=1", b"\nid\n"),
                 Try(arch, "ssh with a root hash: no entry without a password", tmp, "owrt.root_password_hash=" + HASH, port=port),
                 Try(arch, "ssh without a root hash: no entry without a password", tmp, "", port=port + 1)]
        slow = arch != "x86_64"
        end, waiting = time.time() + (420 if slow else 120), True
        while time.time() < end:
            if waiting and all(UP in t.out for t in tries):
                end, waiting = time.time() + (45 if slow else 8), False   # all are up: some more time for keys and ssh
            for t in tries:
                t.step()
            time.sleep(0.1)
            if all(t.p.poll() is not None for t in tries):
                break
        sys.exit(0 if all([t.result() for t in tries]) else 1)


main()
