"""Boot the disk prepared by features-vm.sh and answer its unlock prompts."""

import base64
import os
import re
import socket
import subprocess
import sys
import time
from pathlib import Path

WORK = Path(sys.argv[1])
RESULT = WORK / "result.log"
PROMPT = re.compile(r"Please enter [^\r\n]*?(PIN|passphrase|recovery key)[^\r\n]*?:+")
ESCAPE = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")


def waiting_prompt(text):
    """Which prompt is waiting for input. Plymouth draws it again for each key,
    followed by asterisks, and those copies must not be answered."""
    found = list(PROMPT.finditer(ESCAPE.sub("", text)))
    if not found:
        return None
    last = found[-1]
    rest = last.string[last.end():]
    if "*" in rest:
        return None
    return "pin" if last.group(1) == "PIN" else "key"


def credential(name, path):
    data = base64.b64encode((WORK / path).read_bytes()).decode()
    return ["-smbios", f"type=11,value=io.systemd.credential.binary:{name}={data}"]


def boot(name, pin, key, tpm="tpm", pin_limit=1, timeout=900):
    """Run until the guest powers off. Returns how many of each prompt it answered."""
    print(f"\n== Boot: {name}", flush=True)
    state = WORK / tpm
    state.mkdir(exist_ok=True)
    tpm_socket = f"{state}/socket"
    swtpm = subprocess.Popen(
        ["swtpm", "socket", "--tpm2", "--tpmstate", f"dir={state}",
         "--ctrl", f"type=unixio,path={tpm_socket}"]
    )
    while not os.path.exists(tpm_socket):
        time.sleep(0.1)
    console, guest = WORK / "console.sock", None
    console.unlink(missing_ok=True)
    # tpm-tis and not tpm-crb: on an AMD host, the kernel does not read random
    # numbers from tpm-crb, and those reads are what breaks the TPM after resuming
    qemu = subprocess.Popen(
        ["qemu-system-x86_64", "-machine", "q35,accel=kvm", "-cpu", "host",
         "-smp", "4", "-m", "4G",
         "-drive", "if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd",
         "-drive", f"if=pflash,format=raw,file={WORK}/vars.fd",
         "-drive", f"if=virtio,format=raw,file={WORK}/disk.raw",
         "-chardev", f"socket,id=tpm,path={tpm_socket}",
         "-tpmdev", "emulator,id=tpm0,chardev=tpm", "-device", "tpm-tis,tpmdev=tpm0",
         "-nic", "user,model=virtio-net-pci", "-device", "virtio-vga", "-display", "none",
         *credential("features-test.script", "stages.sh"),
         *credential("systemd.extra-unit.features-test.service", "stages.service"),
         *credential("systemd.unit-dropin.graphical.target", "dropin.conf"),
         "-serial", f"unix:{console},server=on,wait=off",
         "-chardev", f"file,id=result,path={RESULT},append=on", "-serial", "chardev:result"]
    )
    answered = {"pin": 0, "key": 0}
    try:
        while guest is None:
            try:
                guest = socket.socket(socket.AF_UNIX)
                guest.connect(str(console))
            except OSError:
                guest = None
                time.sleep(0.2)
        guest.settimeout(1)
        end, pending, seen = time.monotonic() + timeout, "", None
        answers = {"pin": pin, "key": key}
        while qemu.poll() is None:
            if time.monotonic() > end:
                raise SystemExit(f"ERROR: {name}: timed out")
            try:
                data = guest.recv(4096).decode(errors="replace")
                sys.stdout.write(data)
                sys.stdout.flush()
                pending = (pending + data)[-4000:]
            except TimeoutError:
                pass
            except OSError:
                break
            kind = waiting_prompt(pending)
            if kind is None:
                seen = None
                continue
            # Give a redraw in progress time to finish
            seen = seen or time.monotonic()
            if time.monotonic() - seen < 2:
                continue
            guest.sendall(answers[kind].encode() + b"\r")
            answered[kind] += 1
            pending, seen = "", None
            if answered["pin"] > pin_limit or answered["key"] > 3:
                raise SystemExit(f"ERROR: {name}: too many prompts: {answered}")
        qemu.wait(60)
    finally:
        qemu.kill()
        swtpm.terminate()
        swtpm.wait()
        Path(tpm_socket).unlink(missing_ok=True)
    print(f"\n-- answered: {answered}", flush=True)
    return answered


def check(stage):
    log = RESULT.read_text(errors="replace") if RESULT.exists() else ""
    if "features-test FAILED" in log or stage not in log:
        raise SystemExit(f"ERROR: expected '{stage}' in the guest's log:\n{log}")
    return log


def recovery_key(log):
    return re.findall(r"RECOVERY=(\S+)", log)[-1]


# The guest restarts after enabling, so this run asks for the password and the PIN
used = boot("enable, restart and hibernate", "old-password", "old-password", pin_limit=2)
key = recovery_key(check("ok: enable"))
if not used["pin"]:
    raise SystemExit("ERROR: the disk was not unlocked with the TPM")

boot("resume from hibernation", "old-password", key)
key = recovery_key(check("ok: hibernate"))

used = boot("forgotten PIN", "wrong", key, pin_limit=5)
check("ok: wrong-pin")
if not used["pin"] or not used["key"]:
    raise SystemExit(f"ERROR: unexpected prompts: {used}")

boot("another TPM", "old-password", key, tpm="other-tpm")
check("ok: other-tpm")

used = boot("disk lock disabled", "wrong", "new-password")
print(check("features-test result: PASS"))
if used["pin"]:
    raise SystemExit("ERROR: the PIN was asked for after disabling")
