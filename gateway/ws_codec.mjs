import crypto from "node:crypto";

const WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";

export const OP_CONT = 0x0;
export const OP_TEXT = 0x1;
export const OP_BIN = 0x2;
export const OP_CLOSE = 0x8;
export const OP_PING = 0x9;
export const OP_PONG = 0xa;

export function buildAcceptKey(secWebSocketKey) {
  return crypto.createHash("sha1").update(String(secWebSocketKey) + WS_GUID).digest("base64");
}

export function encodeFrame(opcode, payload, fin = true) {
  const buf = Buffer.isBuffer(payload) ? payload : Buffer.from(payload ?? "", "utf8");
  const len = buf.length;
  let headerLen = 2;
  if (len >= 126 && len <= 0xffff) headerLen = 4;
  else if (len > 0xffff) headerLen = 10;

  const out = Buffer.allocUnsafe(headerLen + len);
  out[0] = (fin ? 0x80 : 0x00) | (opcode & 0x0f);
  if (headerLen === 2) {
    out[1] = len;
  } else if (headerLen === 4) {
    out[1] = 126;
    out.writeUInt16BE(len, 2);
  } else {
    out[1] = 127;
    out.writeBigUInt64BE(BigInt(len), 2);
  }
  if (len > 0) buf.copy(out, headerLen);
  return out;
}

export function encodeTextFrame(textOrBuf) {
  return encodeFrame(OP_TEXT, textOrBuf, true);
}

export function encodeCloseFrame(code = 1000, reason = "") {
  const rbuf = Buffer.from(String(reason || ""), "utf8");
  const payload = Buffer.allocUnsafe(2 + rbuf.length);
  payload.writeUInt16BE(code & 0xffff, 0);
  if (rbuf.length > 0) rbuf.copy(payload, 2);
  return encodeFrame(OP_CLOSE, payload, true);
}

export class WsSocket {
  constructor(socket, {
    maxFrameBytes = 4 * 1024 * 1024,
    maxWriteBuffer = 2 * 1024 * 1024,
    onMessage = null,
    onClose = null,
  } = {}) {
    this.socket = socket;
    this.maxFrameBytes = maxFrameBytes;
    this.maxWriteBuffer = maxWriteBuffer;
    this.onMessage = onMessage;
    this.onClose = onClose;
    this.closed = false;

    this._bufs = [];
    this._bufLen = 0;
    this._fragOp = null;
    this._fragChunks = [];
    this._fragBytes = 0;

    socket.setNoDelay(true);
    socket.on("data", (chunk) => this._onData(chunk));
    socket.on("close", () => this._finish(1006, ""));
    socket.on("error", () => this._finish(1006, ""));
  }

  _finish(code, reason) {
    if (this.closed) return;
    this.closed = true;
    this._bufs.length = 0;
    this._bufLen = 0;
    this._fragChunks.length = 0;
    if (this.onClose) {
      try {
        this.onClose(code, reason);
      } catch {}
    }
  }

  _consume(n) {
    if (this._bufs.length === 1) {
      const b = this._bufs[0];
      const out = b.subarray(0, n);
      if (n === b.length) {
        this._bufs.length = 0;
      } else {
        this._bufs[0] = b.subarray(n);
      }
      this._bufLen -= n;
      return out;
    }
    const flat = Buffer.concat(this._bufs, this._bufLen);
    const out = flat.subarray(0, n);
    if (n < flat.length) {
      this._bufs = [flat.subarray(n)];
    } else {
      this._bufs = [];
    }
    this._bufLen -= n;
    return out;
  }

  _peekBytes(needed) {
    if (this._bufs.length > 1) {
      const flat = Buffer.concat(this._bufs, this._bufLen);
      this._bufs = [flat];
    }
    return this._bufs[0].subarray(0, needed);
  }

  _onData(chunk) {
    if (this.closed) return;
    this._bufs.push(chunk);
    this._bufLen += chunk.length;

    while (!this.closed && this._bufLen >= 2) {
      const head = this._peekBytes(Math.min(14, this._bufLen));
      const b0 = head[0];
      const b1 = head[1];
      const fin = (b0 & 0x80) !== 0;
      const opcode = b0 & 0x0f;
      const masked = (b1 & 0x80) !== 0;
      if (!masked) {
        this.close(1002, "unmasked frame");
        return;
      }
      let offset = 2;
      let payloadLen = b1 & 0x7f;
      if (payloadLen === 126) {
        if (this._bufLen < 4) return;
        payloadLen = head.readUInt16BE(2);
        offset = 4;
      } else if (payloadLen === 127) {
        if (this._bufLen < 10) return;
        const bigLen = head.readBigUInt64BE(2);
        if (bigLen > BigInt(this.maxFrameBytes)) {
          this.close(1009, "frame too big");
          return;
        }
        payloadLen = Number(bigLen);
        offset = 10;
      }
      if (payloadLen > this.maxFrameBytes) {
        this.close(1009, "frame too big");
        return;
      }
      const frameLen = offset + 4 + payloadLen;
      if (this._bufLen < frameLen) return;

      const raw = this._consume(frameLen);
      const m0 = raw[offset];
      const m1 = raw[offset + 1];
      const m2 = raw[offset + 2];
      const m3 = raw[offset + 3];
      const mask = [m0, m1, m2, m3];
      const payload = Buffer.allocUnsafe(payloadLen);
      const start = offset + 4;
      for (let i = 0; i < payloadLen; i++) {
        payload[i] = raw[start + i] ^ mask[i & 3];
      }

      if (opcode === OP_CLOSE) {
        let code = 1000;
        let reason = "";
        if (payloadLen >= 2) {
          code = payload.readUInt16BE(0);
          reason = payload.subarray(2).toString("utf8");
        }
        this.close(code, reason);
        return;
      }
      if (opcode === OP_PING) {
        this.sendRaw(encodeFrame(OP_PONG, payload, true));
        continue;
      }
      if (opcode === OP_PONG) {
        continue;
      }

      if (opcode === OP_TEXT || opcode === OP_BIN) {
        if (fin && this._fragOp === null) {
          this._deliver(opcode, payload);
        } else {
          if (this._fragOp !== null) {
            this.close(1002, "unexpected fragmented frame");
            return;
          }
          this._fragOp = opcode;
          this._fragChunks = [payload];
          this._fragBytes = payload.length;
        }
      } else if (opcode === OP_CONT) {
        if (this._fragOp === null) {
          this.close(1002, "unexpected continuation");
          return;
        }
        this._fragBytes += payload.length;
        if (this._fragBytes > this.maxFrameBytes) {
          this.close(1009, "fragmented message too big");
          return;
        }
        this._fragChunks.push(payload);
        if (fin) {
          const full = Buffer.concat(this._fragChunks, this._fragBytes);
          const fop = this._fragOp;
          this._fragOp = null;
          this._fragChunks = [];
          this._fragBytes = 0;
          this._deliver(fop, full);
        }
      } else {
        this.close(1002, "unsupported opcode");
        return;
      }
    }
  }

  _deliver(opcode, payload) {
    if (this.closed || !this.onMessage) return;
    try {
      this.onMessage(opcode === OP_TEXT ? payload.toString("utf8") : payload, opcode);
    } catch {}
  }

  sendRaw(frameBuf) {
    if (this.closed || this.socket.destroyed) return false;
    if (this.socket.writableLength > this.maxWriteBuffer) {
      // Backpressure limit exceeded: drop slow consumer safely.
      this.close(1008, "slow consumer backpressure");
      return false;
    }
    this.socket.write(frameBuf);
    return true;
  }

  sendText(textOrBuf) {
    return this.sendRaw(encodeTextFrame(textOrBuf));
  }

  close(code = 1000, reason = "") {
    if (this.closed) return;
    const closeCode = code;
    const closeReason = reason;
    if (!this.socket.destroyed) {
      try {
        this.socket.end(encodeCloseFrame(closeCode, closeReason));
      } catch {}
      setTimeout(() => {
        try {
          if (!this.socket.destroyed) this.socket.destroy();
        } catch {}
      }, 50).unref();
    }
    this._finish(closeCode, closeReason);
  }
}
