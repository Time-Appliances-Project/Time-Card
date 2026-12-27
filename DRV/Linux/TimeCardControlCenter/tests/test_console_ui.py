# SPDX-License-Identifier: MIT
"""Exercise native controls under Xvfb with a private pseudoterminal."""

import os
import sys
import time
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "studio"))


@unittest.skipUnless(
    sys.platform == "linux" and os.getenv("DISPLAY"), "Needs Linux, GTK 3 and a display"
)
class ConsoleTests(unittest.TestCase):
    def setUp(self):
        import gi

        gi.require_version("Gtk", "3.0")
        from gi.repository import Gtk

        self.gtk = Gtk
        self.window = Gtk.Window()
        self.addCleanup(self.window.destroy)

    def children(self, container):
        for child in container.get_children():
            yield child
            if isinstance(child, self.gtk.Container):
                yield from self.children(child)

    def wait(self, condition):
        end = time.monotonic() + 4
        while not condition():
            if time.monotonic() >= end:
                self.fail("Timed out waiting for GTK")
            self.gtk.main_iteration_do(False)
            time.sleep(0.002)

    def test_local_receiver(self):
        import pty
        import select
        import struct
        import termios

        import receiver
        import serial_lab

        gtk = self.gtk
        master, slave = pty.openpty()
        self.addCleanup(os.close, slave)
        self.addCleanup(os.close, master)
        old = termios.tcgetattr(slave)
        box = gtk.Box(orientation=gtk.Orientation.VERTICAL)
        self.window.add(box)
        with patch.object(serial_lab, "message", return_value=True):
            serial_lab.serial_lab(
                box, self.window, SimpleNamespace(ssh=None, demo=False)
            )
            self.window.show_all()
            widgets = list(self.children(box))
            controls = {w.get_label(): w for w in widgets if isinstance(w, gtk.Button)}
            port = next(w for w in widgets if isinstance(w, gtk.ComboBoxText))
            port.remove_all()
            port.append_text(os.ttyname(slave))
            port.set_active(0)
            controls["Open"].clicked()
            self.assertNotEqual(termios.tcgetattr(slave), old)
            buf = next(w for w in widgets if isinstance(w, gtk.TextView)).get_buffer()

            def text():
                return buf.get_text(*buf.get_bounds(), True)

            def sent():
                self.assertTrue(select.select([master], [], [], 2)[0])
                return os.read(master, 256)

            os.write(master, receiver.sample())
            self.wait(lambda: "NAV-SAT" in text())
            controls["Read RAM"].clicked()
            name = "Measurement interval (ms)"
            self.assertEqual(sent(), receiver.read_rate(name))

            def reply(value):
                os.write(
                    master,
                    receiver.ubx(6, 0x8B, struct.pack("<IIH", 1, 0x30210001, value)),
                )

            reply(1000)
            self.wait(lambda: "= 1000" in text())
            target = next(
                w
                for w in widgets
                if isinstance(w, gtk.Entry) and w.get_placeholder_text() == "Value"
            )
            target.set_text("500")
            controls["Review change"].clicked()
            self.assertEqual(
                sent(),
                receiver.write_rate(name, 500, (name, 1000, time.monotonic()))
                + receiver.read_rate(name),
            )
            reply(500)
            self.wait(lambda: "readback verified" in text())
            import atomic_serial

            def query(name):
                cmd = next(
                    w
                    for w in widgets
                    if isinstance(w, gtk.ComboBoxText)
                    and any(r[0] == "SA.53 " + name for r in w.get_model())
                )
                cmd.set_active(
                    next(
                        i
                        for i, r in enumerate(cmd.get_model())
                        if r[0] == "SA.53 " + name
                    )
                )
                controls["Query"].clicked()
                return sent()

            def respond(body):
                os.write(
                    master,
                    ("[" + body + "|" + atomic_serial.check(body) + "]").encode(),
                )

            self.assertTrue(query("device?").startswith(b"{device?#01|"))
            respond("#01=MAC-SA53")
            self.wait(lambda: "MAC-SA53" in text())
            self.assertTrue(query("PpsWidth").startswith(b"{get#02,PpsWidth|"))
            respond("#02=120")
            self.wait(lambda: "PpsWidth   120" in text())
            atomic = next(
                w
                for w in widgets
                if isinstance(w, gtk.Entry) and w.get_placeholder_text() == "Integer"
            )
            atomic.set_text("200")
            controls["Review clock change"].clicked()
            self.assertTrue(sent().startswith(b"{set,PpsWidth,200}{get#03,PpsWidth|"))
            respond("#03=200")
            self.wait(lambda: "PpsWidth   200   verified" in text())
            controls["Close"].clicked()
            self.assertEqual(termios.tcgetattr(slave), old)

    def test_capture_and_record(self):
        import json
        import tempfile

        import console

        gtk = self.gtk
        console.console(self.window, SimpleNamespace(ssh=None, demo=True))
        self.window.show_all()
        widgets = list(self.children(self.window))
        labels = [w for w in widgets if isinstance(w, gtk.Label)]
        controls = {w.get_label(): w for w in widgets if isinstance(w, gtk.Button)}

        def contains(word):
            return any(word in (label.get_text() or "") for label in labels)

        self.wait(
            lambda: any(
                len(v.get_model())
                for v in widgets
                if isinstance(v, gtk.TreeView) and v.get_model() is not None
            )
        )
        for book in (w for w in widgets if isinstance(w, gtk.Notebook)):
            for i in range(book.get_n_pages()):
                if "3D" in (book.get_tab_label_text(book.get_nth_page(i)) or ""):
                    book.set_current_page(i)
        controls["Capture orientation"].clicked()
        self.wait(lambda: contains("60 rotations"))
        self.wait(lambda: contains("Simulation replay"))
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "imu.json"
            with patch.object(console, "choose", return_value=path):
                controls["Export motion"].clicked()
            self.assertEqual(len(json.loads(path.read_text())["samples"]), 60)
            path = Path(folder) / "record.jsonl"
            with patch.object(console, "choose", return_value=path):
                controls["Record"].clicked()
                self.wait(lambda: path.exists() and path.stat().st_size)
                controls["Record"].clicked()
            self.assertTrue(json.loads(path.read_text().splitlines()[0]))

    def test_simulated_settings(self):
        import console

        gtk = self.gtk
        console.console(self.window, SimpleNamespace(ssh=None, demo=True))
        self.window.show_all()
        views = [w for w in self.children(self.window) if isinstance(w, gtk.TreeView)]

        def value(name):
            return next(
                (r[1] for view in views for r in view.get_model() if r[0] == name), None
            )

        self.wait(lambda: value("clock_source") == "TOD")
        for key, new, accept in [
            ("clock_source", "PPS", True),
            ("sma1", "OUT: PHC", False),
            ("gen1/signal", "1000000000 50 250000000 1", True),
            ("LED/gnss1/brightness", "10", True),
        ]:
            old = value(key)
            view, index = next(
                (v, i)
                for v in views
                for i, r in enumerate(v.get_model())
                if r[0] == key
            )

            def fill(dialog, new=new):
                for widget in self.children(dialog):
                    if isinstance(widget, gtk.ComboBoxText):
                        widget.set_active(
                            next(
                                i
                                for i, r in enumerate(widget.get_model())
                                if r[0] == new
                            )
                        )
                    if isinstance(widget, gtk.Entry):
                        widget.set_text(new)
                return gtk.ResponseType.OK

            with (
                patch.object(gtk.Dialog, "run", fill),
                patch.object(console, "message", return_value=accept) as confirm,
            ):
                view.row_activated(
                    gtk.TreePath.new_from_indices([index]), view.get_column(0)
                )
                self.wait(lambda: confirm.called)
                self.wait(
                    lambda key=key, accept=accept: any(
                        isinstance(w, gtk.Label)
                        and w.get_text()
                        == ("Verified readback for " + key if accept else "Cancelled")
                        for w in self.children(self.window)
                    )
                )
                self.assertEqual(value(key), new if accept else old)
        self.assertEqual(value("gen1/running"), "1")
