// Use the app's CoreMIDI and file panels when the system renderer has no Web MIDI or file writer.
const bridge = window.webkit?.messageHandlers?.instrument;
if (bridge) {
  const call = (op, data = {}) => bridge.postMessage({ op, ...data });
  const ports = new Map();
  window.studioMidiLost = (id) => {
    const port = ports.get(id);
    if (port) {
      port.state = "disconnected";
      port.connection = "closed";
      port.dispatchEvent(new Event("statechange"));
    }
    if (self === top) document.querySelector("#console")?.contentWindow?.studioMidiLost?.(id);
  };
  window.studioMidiReceive = (id, bytes) => {
    const p = ports.get(id);
    if (p && p.connection === "open")
      p.onmidimessage?.({ data: new Uint8Array(bytes) });
    if (self === top) {
      const child = document.querySelector("#console")?.contentWindow;
      if (child) child.studioMidiReceive?.(id, bytes);
    }
  };
  class InstrumentPort extends EventTarget {
    constructor(item) {
      super();
      Object.assign(this, item);
      this.state = "connected";
      this.connection = "closed";
    }
    async open() {
      await call("midiOpen", { id: this.id });
      this.connection = "open";
      return this;
    }
    async close() {
      this.connection = "closed";
      await call("midiClose", { id: this.id });
      return this;
    }
    send(bytes) {
      if (this.connection !== "open")
        throw Error("Time Stick is not connected");
      call("midiSend", { id: this.id, bytes: Array.from(bytes) }).catch(() => {
        this.state = "disconnected";
        this.dispatchEvent(new Event("statechange"));
      });
    }
  }
  Object.defineProperty(navigator, "requestMIDIAccess", {
    value: async () => {
      const access = {
        inputs: new Map(),
        outputs: new Map(),
        sysexEnabled: true,
      };
      const devices = await call("midiList");
      for (const device of devices) {
        const port = new InstrumentPort(device);
        ports.set(device.id, port);
        (device.input ? access.inputs : access.outputs).set(device.id, port);
      }
      return access;
    },
  });
  window.showSaveFilePicker = async ({ suggestedName }) => {
    await call("record", { name: suggestedName });
    return {
      createWritable: async () => ({
        write: (text) => call("append", { text }),
        close: () => call("close"),
      }),
    };
  };
  // All exports, including bundled instrument downloads, use the native save sheet.
  const original = HTMLAnchorElement.prototype.click;
  HTMLAnchorElement.prototype.click = function () {
    if (!this.download || !this.href.startsWith("blob:"))
      return original.call(this);
    const name = this.download;
    fetch(this.href)
      .then((r) => r.blob())
      .then((blob) => {
        const reader = new FileReader();
        reader.onload = () =>
          call("save", { name, bytes: reader.result.split(",")[1] }).catch(
            (e) => {
              if (!String(e).includes("Cancelled")) throw e;
            },
          );
        reader.readAsDataURL(blob);
      });
  };
}
