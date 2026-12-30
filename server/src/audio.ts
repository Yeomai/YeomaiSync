import type { WebSocket } from "ws";

// Each desktop connection is consumed by one call. Never reuse it across peers.
export class AudioRelay {
  private listeners = new Map<string, WebSocket>();
  private sessions = new Map<WebSocket, string>();

  disconnect(keep: (session: string) => boolean) {
    for (const [socket, id] of this.sessions) if (!keep(id)) socket.terminate();
  }

  attach(socket: WebSocket, session: string, device: string, platform: string, target?: string) {
    const desktop = platform === "windows" || platform === "macos";
    if (!device || (desktop ? target !== undefined :
        !["ios","android"].includes(platform) || !target || target === device)) {
      socket.close(1008, "invalid audio role");
      return;
    }
    this.sessions.set(socket, session);
    const heartbeat = setInterval(() => {
      if (!alive) return socket.terminate();
      alive = false;
      socket.ping();
    }, 15000);
    heartbeat.unref();
    let alive = true;
    socket.on("pong", () => { alive = true; });
    socket.on("error", () => socket.terminate());
    socket.once("close", () => {
      clearInterval(heartbeat);
      this.sessions.delete(socket);
      if (this.listeners.get(device) === socket) this.listeners.delete(device);
    });
    if (desktop) {
      this.listeners.get(device)?.terminate();
      this.listeners.set(device, socket);
      socket.on("message", () => {
        if (this.listeners.get(device) === socket) socket.terminate();
      });
      return;
    }
    const receiver = this.listeners.get(target!);
    if (!receiver || receiver.readyState !== 1) {
      socket.close(1013, "receiver unavailable");
      return;
    }
    this.listeners.delete(target!);
    const pipe = (from: WebSocket, to: WebSocket, source: string) => {
      let start = Date.now(), count = 0;
      from.once("close", () => to.close());
      from.on("message", (data, binary) => {
        if (Date.now() - start >= 1000) { start = Date.now(); count = 0; }
        if (++count > 120 || !Buffer.isBuffer(data) || data.length > 4096 ||
            (binary && from === receiver)) return from.terminate();
        if (to.readyState !== 1 || to.bufferedAmount > 8192) return from.terminate();
        to.send(data, { binary });
      });
      to.send(JSON.stringify({ peer: source }));
    };
    pipe(socket, receiver, device);
    pipe(receiver, socket, target!);
  }
}
