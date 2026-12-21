import json
import os
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import Mock, patch

import ssh_channel


class WindowsTransport(unittest.TestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.profile = self.root / "Time Card Studio/Timing/direct-ssh.json"
        self.profile.parent.mkdir(parents=True)
        self.dest = "lab@timing.example"
        self.lib = Mock()
        self.client = self.lib.SSHClient.return_value
        for ctx in (
            patch.dict(os.environ, LOCALAPPDATA=temp.name),
            patch.object(sys, "path", list(sys.path)),
            patch.dict(sys.modules, paramiko=self.lib),
            patch.object(Path, "home", return_value=self.root),
        ):
            ctx.start()
            self.addCleanup(ctx.stop)

    def test_system_default(self):
        self.assertIsNone(ssh_channel.connect(self.dest, "worker"))
        self.profile.write_text(json.dumps({self.dest: "labkey"}))
        self.assertIsNone(ssh_channel.connect("other@timing.example", "worker"))
        self.lib.SSHClient.assert_not_called()

    def test_refuses_untrusted_host_and_invalid_key_path(self):
        self.profile.write_text(json.dumps({self.dest: "../other"}))
        with self.assertRaises(ValueError):
            ssh_channel.connect(self.dest, "worker")
        self.profile.write_text(json.dumps({self.dest: "labkey"}))
        self.client.get_host_keys.return_value.lookup.return_value = None
        with self.assertRaisesRegex(OSError, "known_hosts"):
            ssh_channel.connect(self.dest, "worker")
        self.client.connect.assert_not_called()
        self.client.close.assert_called_once()

    def test_named_key_only_and_shutdown(self):
        self.profile.write_text(json.dumps({self.dest: "labkey"}))
        self.client.exec_command.return_value = (Mock(), Mock(), Mock())
        worker = ssh_channel.connect(self.dest, "worker")
        self.client.load_host_keys.assert_called_once_with(str(self.root / ".ssh/known_hosts"))
        self.client.set_missing_host_key_policy.assert_called_once_with(self.lib.RejectPolicy.return_value)
        options = self.client.connect.call_args.kwargs
        self.assertFalse(options["allow_agent"])
        self.assertFalse(options["look_for_keys"])
        self.assertEqual(options["key_filename"], str(self.root / ".ssh/labkey"))
        worker.wait(timeout=0)
        self.client.close.assert_called_once()
