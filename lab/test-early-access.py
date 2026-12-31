#!/usr/bin/env python3
"""No way in before the login: boots an image in QEMU (UEFI, no disk) and tries.

  lab/test-early-access.py IMAGE.efi

- key f and Enter from the first second on, and failsafe= in the options
- ssh without a password during the whole start, with and without a root hash
Needs qemu-system-x86_64 with KVM, OVMF, objcopy, ssh. Takes about a minute.
"""
import os
import re
import select
import subprocess
import sys
import tempfile
import time

OVMF = os.environ.get("OVMF_CODE", "/usr/share/OVMF/OVMF_CODE_4M.fd")
HASH = "$6$abcdefgh$" + "x" * 86   # well-formed, matches no password
SSH = ["ssh", "-F", "/dev/null", "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null",
       "-o", "LogLevel=ERROR", "-o", "PreferredAuthentications=none"]


class Try:
    def __init__(self, name, tmp, options, keys=b"", port=0):
        self.name, self.keys, self.port, self.out, self.last = name, keys, port, b"", 0
        self.ssh, self.refused, self.let_in = [], 0, 0
        nic = "user,model=e1000,hostfwd=tcp:127.0.0.1:%d-:22" % port if port else "none"
        self.p = subprocess.Popen(
            ["qemu-system-x86_64", "-enable-kvm", "-cpu", "host", "-smp", "2", "-m", "4096",
             "-machine", "q35,memory-backend=m0", "-object", "memory-backend-memfd,id=m0,size=4096M,share=on",
             "-drive", "if=pflash,format=raw,readonly=on,file=" + OVMF, "-kernel", tmp + "/linux",
             "-initrd", tmp + "/initrd", "-append", "console=tty1 console=ttyS0,115200n8 owrt.autostart=no " + options,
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
            self.ssh.append(subprocess.Popen(["timeout", "8"] + SSH + ["-p", str(self.port), "root@127.0.0.1", "id"],
                                             stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT))

    def result(self):
        self.p.kill()
        started = b"Please press Enter" in self.out
        shell = re.search(rb"uid=0\(root\)|failsafe:/#", self.out) is not None
        good = started and not shell and not self.let_in and (self.refused > 0 or not self.port)
        print("%-4s %s%s" % ("ok" if good else "FAIL", self.name, "" if good else
              ": login prompt %s, root shell %s, ssh let in %d, refused %d" % (started, shell, self.let_in, self.refused)))
        if not good:
            print("     | " + "\n     | ".join(self.out.decode("utf-8", "replace").replace("\r", "").splitlines()[-4:]))
        return good


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    with tempfile.TemporaryDirectory() as tmp:
        for part in ("linux", "initrd"):
            subprocess.run(["objcopy", "-O", "binary", "--only-section=." + part, sys.argv[1], tmp + "/" + part], check=True)
        port = 20000 + os.getpid() * 2 % 20000
        tries = [Try("key f gives no shell", tmp, "", b"f\nid\n"),
                 Try("failsafe= gives no shell", tmp, "failsafe=1", b"\nid\n"),
                 Try("ssh with a root hash: no entry without a password", tmp, "owrt.root_password_hash=" + HASH, port=port),
                 Try("ssh without a root hash: no entry without a password", tmp, "", port=port + 1)]
        end = time.time() + 55
        while time.time() < end:
            for t in tries:
                t.step()
            time.sleep(0.1)
        sys.exit(0 if all([t.result() for t in tries]) else 1)


main()
