# SPDX-License-Identifier: MIT
"""Linux instrument windows launched by Time Card Studio."""

import argparse
import json
import os
import re
import subprocess
import sys
from pathlib import Path
from urllib.parse import urlsplit

import gi

gi.require_version("Gtk", "3.0")
from gi.repository import GLib, Gtk

ROOT = Path(__file__).resolve().parents[1]
PAGES = {
    "design": "Designer",
    "hostpage": "Clocks & ports",
    "bench": "Servo lab",
    "charts": "Analyzer",
    "logs": "Logbook",
    "stickpage": "Time Stick",
    "boxpage": "PTPBox",
    "measure": "Measurements",
}


def button(title, callback):
    widget = Gtk.Button(label=title)
    widget.connect("clicked", lambda _: callback())
    return widget


def message(parent, text, confirm=False):
    dialog = Gtk.MessageDialog(
        transient_for=parent,
        modal=True,
        message_type=Gtk.MessageType.QUESTION if confirm else Gtk.MessageType.INFO,
        buttons=Gtk.ButtonsType.OK_CANCEL if confirm else Gtk.ButtonsType.CLOSE,
        text=text,
    )
    answer = dialog.run()
    dialog.destroy()
    return answer == Gtk.ResponseType.OK


def choose(window, save=False, title="Open"):
    panel = Gtk.FileChooserNative.new(
        title,
        window,
        Gtk.FileChooserAction.SAVE if save else Gtk.FileChooserAction.OPEN,
        "Save" if save else "Open",
        "Cancel",
    )
    if save:
        panel.set_current_name(title)
        panel.set_do_overwrite_confirmation(True)
    path = panel.get_filename() if panel.run() == Gtk.ResponseType.ACCEPT else None
    panel.destroy()
    return path


def timing(window, options):
    gi.require_version("WebKit2", "4.1")
    from gi.repository import WebKit2 as Web

    command = [sys.executable, "-u", str(ROOT / "TimingStudio/studio.py"), "--native"]
    if options.ssh:
        command.extend(["--ssh", options.ssh])
    elif os.getenv("SNAP"):
        command.extend(["--tool-dir", str(ROOT / "bin")])
    if options.observe:
        command.append("--observe")
    if options.control:
        command.append("--control")
    if options.offline:
        command.append("--offline")
    proc = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE)

    def finish(*_):
        proc.stdin.close()
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.terminate()
            proc.wait(timeout=3)

    window.connect("destroy", finish)
    url = proc.stdout.readline(256).decode().strip()
    if not re.fullmatch(r"http://127\.0\.0\.1:[0-9]+/start/[a-f0-9]{64}", url):
        raise RuntimeError("Could not open the protected timing session.")
    origin = urlsplit(url).netloc
    box_origin = "127.0.0.1:" + str(urlsplit(url).port + 1)
    context = Web.WebContext.new_ephemeral()
    context.get_website_data_manager().set_network_proxy_settings(
        Web.NetworkProxyMode.NO_PROXY, None
    )
    view = Web.WebView.new_with_context(context)
    view.get_settings().set_enable_write_console_messages_to_stdout(options.check)

    def policy(_, decision, kind):
        if kind in (
            Web.PolicyDecisionType.NAVIGATION_ACTION,
            Web.PolicyDecisionType.NEW_WINDOW_ACTION,
        ):
            uri = urlsplit(decision.get_navigation_action().get_request().get_uri())
            if (
                kind == Web.PolicyDecisionType.NAVIGATION_ACTION
                and uri.scheme == "http"
                and uri.netloc == box_origin
                and uri.path == "/standalone/index.html"
            ):
                return False
            if kind == Web.PolicyDecisionType.NEW_WINDOW_ACTION or (
                uri.scheme != "blob" and (uri.scheme != "http" or uri.netloc != origin)
            ):
                decision.ignore()
                return True
        return False

    view.connect("decide-policy", policy)

    def download(_, job):
        def destination(download, name):
            path = choose(window, True, Path(name).name)
            if path:
                download.set_allow_overwrite(True)
                download.set_destination(Path(path).as_uri())
            else:
                download.cancel()
            return True

        job.connect("decide-destination", destination)

    context.connect("download-started", download)
    box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
    bar = Gtk.Box(spacing=5, margin=8)
    status = Gtk.Label(label="Connecting")

    def run(script):
        view.evaluate_javascript(script, -1, None, None, None, None)

    for page, title in PAGES.items():
        bar.pack_start(
            button(title, lambda p=page: run(f"window.studio?.select('{p}')")),
            False,
            False,
            0,
        )
    bar.pack_end(
        button("Stop jobs", lambda: run("window.studio?.halt()")), False, False, 0
    )
    box.pack_start(bar, False, False, 0)
    box.pack_start(view, True, True, 0)
    box.pack_end(status, False, False, 5)
    window.add(box)
    draft = Path(GLib.get_user_data_dir()) / "time-card-studio/workbench.json"
    initial = [options.page]

    def receive(_, result):
        item = json.loads(result.get_js_value().to_json(0))
        if item.get("kind") == "status":
            status.set_text(
                "   •   ".join(
                    map(
                        str,
                        [
                            PAGES.get(item.get("page"), "Timing"),
                            item.get("host") or options.ssh or "Local",
                            item.get("mode", ""),
                            str(item.get("running", 0)) + " jobs",
                        ],
                    )
                )
            )
            if initial:
                run("window.studio?.select(" + json.dumps(initial.pop()) + ")")
            if options.check:
                print(
                    "Workspace ready", status.get_text(), item.get("clocks"), flush=True
                )
        elif item.get("kind") == "draft" and len(item.get("text", "")) < 4000000:
            draft.parent.mkdir(parents=True, exist_ok=True)
            draft.write_text(item["text"])

    from instrument_io import install

    manager = view.get_user_content_manager()
    install(window, manager, run, choose, message)
    manager.connect("script-message-received::timing", receive)
    manager.register_script_message_handler("timing")
    if draft.is_file() and draft.stat().st_size < 4000000:
        script = (
            "localStorage.setItem('studio-draft', "
            + json.dumps(draft.read_text())
            + ");"
        )
        manager.add_script(
            Web.UserScript.new(
                script,
                Web.UserContentInjectedFrames.TOP_FRAME,
                Web.UserScriptInjectionTime.START,
                None,
                None,
            )
        )
    view.load_uri(url)


def remote(window, options):
    window.set_default_size(570, 300)
    box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=12, margin=22)
    window.add(box)
    host, path = Gtk.Entry(), Gtk.Entry()
    host.set_placeholder_text("user@host or SSH alias")
    path.set_text("/usr/local/bin/timecard-remote-bridge")
    box.add(
        Gtk.Label(
            label="Connect over SSH with a trusted host key and public-key login.",
            xalign=0,
        )
    )
    box.add(host)
    box.add(
        Gtk.Label(
            label="Time Card bridge on the host (Windows, Linux or macOS)", xalign=0
        )
    )
    box.add(path)
    shortcuts = Gtk.Box(spacing=6)
    for name, location in [
        ("Linux", "/usr/local/bin/timecard-remote-bridge"),
        (
            "Windows",
            "C:/Program Files/Time Card Studio/Remote Bridge/TimeCardRemoteBridge.exe",
        ),
        (
            "macOS",
            "/Applications/TimeCardTerminalBridge.app/Contents/MacOS/timecard-terminal-bridge",
        ),
    ]:
        shortcuts.add(button(name, lambda value=location: path.set_text(value)))
    box.add(shortcuts)

    def launch(mode):
        address = host.get_text().strip()
        if not re.fullmatch(r"[a-zA-Z0-9_][a-zA-Z0-9_@.:-]{0,180}", address):
            message(window, "Enter a host name or SSH alias.")
            return
        if mode == "desktop":
            cmd = [
                os.environ["STUDIO_APP"],
                "--remote-host",
                address,
                "--remote-bridge",
                path.get_text(),
            ]
        else:
            cmd = [os.environ["STUDIO_TOOLS"], mode, "--ssh", address]
            if mode == "console":
                cmd.extend(
                    ["--bridge", "/usr/local/lib/time-card-studio/card_agent.py"]
                )
            if mode in ("calibration", "hardware"):
                cmd.extend(["--bridge", path.get_text()])
            if mode == "timing" and control.get_active():
                cmd.append("--control")
        subprocess.Popen(cmd)
        window.destroy()

    box.add(button("Linux device console over SSH", lambda: launch("console")))
    box.add(button("Open remote dashboard", lambda: launch("desktop")))
    box.add(button("Open reviewed card controls", lambda: launch("hardware")))
    box.add(button("Calibrate from Windows WiWi GNSS", lambda: launch("calibration")))
    box.add(Gtk.Separator())
    control = Gtk.CheckButton(label="Allow reviewed changes on the Linux timing host")
    box.add(control)
    box.add(button("Open Linux timing workspace", lambda: launch("timing")))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "tool", choices=["timing", "calibration", "hardware", "remote", "console"]
    )
    parser.add_argument("--ssh")
    parser.add_argument("--bridge", default="")
    parser.add_argument("--csv")
    parser.add_argument("--demo", action="store_true")
    parser.add_argument("--page", choices=list(PAGES), default="design")
    parser.add_argument("--offline", action="store_true")
    parser.add_argument(
        "--observe",
        action="store_true",
        help="Enable the optional read-only PTPBox observer",
    )
    parser.add_argument("--control", action="store_true")
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    Gtk.Settings.get_default().set_property("gtk-application-prefer-dark-theme", True)
    import appearance

    appearance.initialize()
    window = Gtk.Window(title="Time Card Studio | " + args.tool.capitalize())
    if os.getenv("STUDIO_ICON"):
        window.set_icon_from_file(os.environ["STUDIO_ICON"])
    window.set_default_size(1280, 800)
    window.connect("destroy", lambda *_: Gtk.main_quit())
    if args.demo and (args.ssh or args.tool != "console"):
        parser.error("Demo mode is for the local device console only.")
    if args.tool == "console":
        if args.ssh and not args.bridge:
            args.bridge = "/usr/local/lib/time-card-studio/card_agent.py"
        from console import console

        console(window, args)
    elif args.tool == "calibration":
        from calibration import calibration

        calibration(window, args)
    elif args.tool == "hardware":
        from hardware import hardware

        hardware(window, args)
    else:
        {"timing": timing, "remote": remote}[args.tool](window, args)
    window.show_all()
    if args.check:
        GLib.timeout_add_seconds(7, window.destroy)
    Gtk.main()


if __name__ == "__main__":
    main()
