"""Direct, opt-in SSH for Windows clients with stalled OpenSSH stdin pipes."""

import json
import os
from pathlib import Path
import re
import sys
import time


def connect(destination, command):
    profile = Path(os.environ["LOCALAPPDATA"]) / "Time Card Studio/Timing/direct-ssh.json"
    if not profile.is_file():
        return None
    config = json.loads(profile.read_text(encoding="utf-8-sig"))
    if destination not in config:
        return None
    user, sep, host = destination.partition("@")
    key = config[destination]
    if not sep or not user or not host or "@" in host or not re.fullmatch(
        r"[a-zA-Z0-9_][a-zA-Z0-9_.-]{0,100}", key
    ):
        raise ValueError("Expected user@host and a private key filename in .ssh.")
    lib = str(Path(__file__).resolve().parent / "ssh_lib")
    if lib not in sys.path:
        sys.path.insert(0, lib)
    import paramiko

    root = Path.home() / ".ssh"
    client = paramiko.SSHClient()
    try:
        client.load_host_keys(str(root / "known_hosts"))
        client.set_missing_host_key_policy(paramiko.RejectPolicy())
        if not client.get_host_keys().lookup(host):
            raise ValueError("Verify the host in your OpenSSH known_hosts first.")
        client.connect(
            hostname=host,
            username=user,
            key_filename=str(root / key),
            look_for_keys=False,
            allow_agent=False,
            timeout=6,
            banner_timeout=8,
            auth_timeout=8,
        )
        client.get_transport().set_keepalive(8)
        return Channel(client, command)
    except Exception as exc:
        client.close()
        raise OSError("SSH connection failed. Check the host key and identity. " + str(exc)) from exc


class Channel:
    """Expose the same input, output and exit lifecycle as the OpenSSH worker."""

    def __init__(self, client, command):
        self.client = client
        self.stdin, self.stdout, self.stderr = client.exec_command(command, timeout=25)
        self.channel = self.stdout.channel

    def poll(self):
        if self.channel.exit_status_ready():
            return self.channel.recv_exit_status()
        return None

    def wait(self, timeout):
        end = time.monotonic() + timeout
        try:
            while self.poll() is None and time.monotonic() < end:
                time.sleep(0.05)
        finally:
            self.terminate()

    def terminate(self):
        self.client.close()
