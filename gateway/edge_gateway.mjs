import cluster from "node:cluster";
import crypto from "node:crypto";
import fs from "node:fs";
import http from "node:http";
import https from "node:https";
import net from "node:net";
import os from "node:os";
import process from "node:process";

import { WsSocket, buildAcceptKey, encodeTextFrame } from "./ws_codec.mjs";

const DEFAULT_MAX_UPLOAD_BYTES = 64 * 1024 * 1024;
const MAX_CHUNK_SIZE = 10 * 1024 * 1024;
const SECRET_ENVELOPE_RATIO = 16 / 9;
const REQUEST_BODY_MARGIN = 2 * 1024 * 1024;

function positiveInt(v) {
  if (typeof v === "boolean") return null;
  const n = Number(v);
  return Number.isInteger(n) && n > 0 ? n : null;
}

function computeMaxHttpBody(coreCfg = {}) {
  const override = positiveInt(coreCfg?.max_request_body_size);
  if (override !== null) return override;
  const payloads = [
    positiveInt(coreCfg?.max_file_size) || DEFAULT_MAX_UPLOAD_BYTES,
    MAX_CHUNK_SIZE,
  ];
  for (const k of ["max_sticker_size", "max_avatar_size"]) {
    const v = positiveInt(coreCfg?.[k]);
    if (v !== null) payloads.push(v);
  }
  return Math.floor(Math.max(...payloads) * SECRET_ENVELOPE_RATIO) + REQUEST_BODY_MARGIN;
}

// Ensure fair connection distribution across workers on Windows as well as Linux.
cluster.schedulingPolicy = cluster.SCHED_RR;

function parseArgs(argv) {
  const args = {};
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (!a.startsWith("--")) continue;
    const key = a.slice(2);
    const next = argv[i + 1];
    if (next === undefined || next.startsWith("--")) {
      args[key] = "true";
    } else {
      args[key] = next;
      i++;
    }
  }
  return args;
}

function aesCipherName(keyLen) {
  if (keyLen === 16) return "aes-128-cbc";
  if (keyLen === 24) return "aes-192-cbc";
  if (keyLen === 32) return "aes-256-cbc";
  throw new Error(`Invalid AES key length: ${keyLen}`);
}

function encryptAesFrame(plainBuf, aesKey) {
  const iv = crypto.randomBytes(16);
  const cipher = crypto.createCipheriv(aesCipherName(aesKey.length), aesKey, iv);
  const c1 = cipher.update(plainBuf);
  const c2 = cipher.final();
  const cipherBuf = Buffer.concat([c1, c2]);
  return `{"iv":"${iv.toString("base64")}","content":"${cipherBuf.toString("base64")}"}`;
}

function decryptAesPayload(ivB64, contentB64, aesKey) {
  const iv = Buffer.from(ivB64, "base64");
  const ct = Buffer.from(contentB64, "base64");
  if (iv.length !== 16 || ct.length === 0 || (ct.length & 15) !== 0) {
    throw new Error("Invalid AES envelope");
  }
  const decipher = crypto.createDecipheriv(aesCipherName(aesKey.length), aesKey, iv);
  return Buffer.concat([decipher.update(ct), decipher.final()]);
}

function decryptRsaOaepSha256(privKeyObj, wrappedBuf) {
  return crypto.privateDecrypt(
    {
      key: privKeyObj,
      padding: crypto.constants.RSA_PKCS1_OAEP_PADDING,
      oaepHash: "sha256",
    },
    wrappedBuf
  );
}

class EdgeBridgeClient {
  constructor(host, port, secret, onFrame, onDisconnect) {
    this.host = host;
    this.port = port;
    this.secret = secret || "";
    this.onFrame = onFrame;
    this.onDisconnect = onDisconnect;
    this.socket = null;
    this.ready = false;
    this.destroyed = false;
    this._rxBuf = Buffer.alloc(0);
    this._pending = [];
    this._reconnectTimer = null;
  }

  connect() {
    if (this.destroyed) return;
    const sock = net.createConnection({ host: this.host, port: this.port });
    sock.setNoDelay(true);
    this.socket = sock;
    this.ready = false;
    this._rxBuf = Buffer.alloc(0);

    sock.on("connect", () => {
      this._writeRawFrame({ op: "hello", secret: this.secret }, true);
    });

    sock.on("data", (chunk) => {
      this._rxBuf = this._rxBuf.length === 0 ? chunk : Buffer.concat([this._rxBuf, chunk]);
      while (this._rxBuf.length >= 4) {
        const len = this._rxBuf.readUInt32BE(0);
        if (len === 0 || len > 16 * 1024 * 1024) {
          sock.destroy();
          return;
        }
        if (this._rxBuf.length < 4 + len) break;
        const body = this._rxBuf.subarray(4, 4 + len).toString("utf8");
        this._rxBuf = this._rxBuf.subarray(4 + len);
        let msg;
        try {
          msg = JSON.parse(body);
        } catch {
          continue;
        }
        if (!this.ready && msg.op === "hello_ok") {
          this.ready = true;
          const queued = this._pending.splice(0, this._pending.length);
          for (const obj of queued) this._writeRawFrame(obj, false);
          continue;
        }
        if (msg.op === "error") {
          sock.destroy();
          return;
        }
        this.onFrame(msg);
      }
    });

    const handleClose = () => {
      if (this.socket !== sock) return;
      this.socket = null;
      this.ready = false;
      this.onDisconnect();
      if (!this.destroyed && !this._reconnectTimer) {
        this._reconnectTimer = setTimeout(() => {
          this._reconnectTimer = null;
          this.connect();
        }, 250).unref();
      }
    };

    sock.on("close", handleClose);
    sock.on("error", handleClose);
  }

  _writeRawFrame(obj, bypassReady) {
    if (this.destroyed || !this.socket || this.socket.destroyed) return false;
    if (!bypassReady && !this.ready) {
      if (this._pending.length < 10000) this._pending.push(obj);
      return true;
    }
    const body = Buffer.from(JSON.stringify(obj), "utf8");
    const hdr = Buffer.allocUnsafe(4);
    hdr.writeUInt32BE(body.length, 0);
    this.socket.write(Buffer.concat([hdr, body]));
    return true;
  }

  send(obj) {
    return this._writeRawFrame(obj, false);
  }

  close() {
    this.destroyed = true;
    if (this._reconnectTimer) clearTimeout(this._reconnectTimer);
    if (this.socket && !this.socket.destroyed) this.socket.destroy();
  }
}

function startWorker(cfg) {
  const privPem = fs.readFileSync(cfg.rsaPriv);
  const rsaPrivKey = crypto.createPrivateKey(privPem);
  const rsaKeyBytes = Math.ceil(
    (rsaPrivKey.asymmetricKeyDetails?.modulusLength || 2048) / 8
  );
  const tlsOpts =
    cfg.tlsCert && cfg.tlsKey
      ? {
          cert: fs.readFileSync(cfg.tlsCert),
          key: fs.readFileSync(cfg.tlsKey),
        }
      : null;
  const createWebServer = (handler) =>
    tlsOpts ? https.createServer(tlsOpts, handler) : http.createServer(handler);
  const withSecurityHeaders = (hdrs) =>
    tlsOpts
      ? { ...hdrs, "Strict-Transport-Security": "max-age=31536000; includeSubDomains" }
      : hdrs;
  let pubCache = { mtimeMs: 0, buf: null };
  if (cfg.rsaPub && fs.existsSync(cfg.rsaPub)) {
    const st = fs.statSync(cfg.rsaPub);
    pubCache = { mtimeMs: st.mtimeMs, buf: fs.readFileSync(cfg.rsaPub) };
  }

  let infoCache = { ts: 0, status: 200, headers: null, body: null };
  const coreAgent = new http.Agent({ keepAlive: true, maxSockets: 256 });

  const clients = new Map(); // cid -> { ws, aesKey, plain, opened, cid }
  const workerTag = `w${cluster.isWorker ? cluster.worker.id : 0}`;
  let nextCidSeq = 1;

  const bridge = new EdgeBridgeClient(
    cfg.coreBridgeHost,
    cfg.coreBridgePort,
    cfg.bridgeSecret,
    (msg) => {
      const op = msg.op;
      if (op === "send") {
        const entry = clients.get(msg.cid);
        if (!entry) return;
        const wireText = entry.plain
          ? msg.payload
          : encryptAesFrame(Buffer.from(msg.payload, "utf8"), entry.aesKey);
        entry.ws.sendText(wireText);
      } else if (op === "fanout") {
        const plainPayload = Buffer.from(msg.payload, "utf8");
        const cids = msg.cids || [];
        let sharedPlainFrame = null;
        for (let i = 0; i < cids.length; i++) {
          const entry = clients.get(cids[i]);
          if (!entry) continue;
          if (entry.plain) {
            if (!sharedPlainFrame) sharedPlainFrame = encodeTextFrame(plainPayload);
            entry.ws.sendRaw(sharedPlainFrame);
          } else {
            entry.ws.sendText(encryptAesFrame(plainPayload, entry.aesKey));
          }
        }
      } else if (op === "close_cid") {
        const entry = clients.get(msg.cid);
        if (!entry) return;
        clients.delete(msg.cid);
        entry.ws.close(msg.code || 1000, msg.reason || "");
      }
    },
    () => {
      // Bridge dropped: close attached virtual clients so clients reconnect cleanly.
      for (const [cid, entry] of clients.entries()) {
        clients.delete(cid);
        entry.ws.close(1012, "core bridge disconnected");
      }
    }
  );
  bridge.connect();

  // ---------------- WebSocket Edge Server ----------------
  const wsHttpServer = createWebServer((req, res) => {
    res.writeHead(426, withSecurityHeaders({ "Content-Type": "text/plain" }));
    res.end("Upgrade Required");
  });

  wsHttpServer.on("upgrade", (req, socket) => {
    const key = req.headers["sec-websocket-key"];
    if (!key) {
      socket.destroy();
      return;
    }
    const accept = buildAcceptKey(key);
    socket.write(
      "HTTP/1.1 101 Switching Protocols\r\n" +
        "Upgrade: websocket\r\n" +
        "Connection: Upgrade\r\n" +
        `Sec-WebSocket-Accept: ${accept}\r\n` +
        "\r\n"
    );

    const cid = `${workerTag}-${nextCidSeq++}`;
    const peerIp =
      (socket.remoteAddress || "127.0.0.1").replace(/^::ffff:/, "");
    const forwardHeaders = { ...req.headers };
    delete forwardHeaders["sec-websocket-key"];
    delete forwardHeaders["sec-websocket-extensions"];

    const entry = {
      cid,
      ws: null,
      aesKey: null,
      plain: false,
      opened: false,
      authTimeout: null,
    };

    entry.authTimeout = setTimeout(() => {
      if (!entry.opened) {
        clients.delete(cid);
        entry.ws?.close(1008, "handshake timeout");
      }
    }, 5000).unref();

    const ws = new WsSocket(socket, {
      maxFrameBytes: 4 * 1024 * 1024,
      maxWriteBuffer: cfg.maxWriteBuffer,
      onMessage: (rawText) => {
        if (typeof rawText !== "string") return;
        let msg;
        try {
          msg = JSON.parse(rawText);
        } catch {
          ws.close(1002, "invalid json");
          return;
        }
        if (!entry.opened) {
          if (entry.authTimeout) {
            clearTimeout(entry.authTimeout);
            entry.authTimeout = null;
          }
          if (msg.type === "REQ.PLAIN_TRANSPORT") {
            if (!cfg.allowPlaintext) {
              ws.close(1008, "plaintext rejected");
              return;
            }
            entry.plain = true;
            entry.opened = true;
            bridge.send({ op: "open", cid, ip: peerIp, headers: forwardHeaders });
            return;
          }
          if (msg.type === "REQ.UPDATE_AES_KEY" && typeof msg.aes_key === "string") {
            try {
              const wrapped = Buffer.from(msg.aes_key, "base64");
              if (wrapped.length !== rsaKeyBytes) throw new Error("bad rsa len");
              const aesKey = decryptRsaOaepSha256(rsaPrivKey, wrapped);
              if (aesKey.length !== 16 && aesKey.length !== 24 && aesKey.length !== 32) {
                throw new Error("bad aes len");
              }
              entry.aesKey = aesKey;
              entry.opened = true;
              bridge.send({ op: "open", cid, ip: peerIp, headers: forwardHeaders });
              return;
            } catch {
              ws.close(1008, "bad key");
              return;
            }
          }
          ws.close(1008, "handshake required");
          return;
        }

        // Subsequent frames: decrypt unless plaintext mode
        let innerStr = rawText;
        let innerObj = msg;
        if (!entry.plain) {
          try {
            const plainBuf = decryptAesPayload(msg.iv, msg.content, entry.aesKey);
            innerStr = plainBuf.toString("utf8");
            innerObj = JSON.parse(innerStr);
          } catch {
            ws.close(1008, "decrypt failed");
            return;
          }
        }
        // Handle lightweight heartbeat PING/PONG directly at the edge!
        if (innerObj && innerObj.type === "PING") {
          const pongJson = '{"type":"PONG"}';
          entry.ws.sendText(
            entry.plain ? pongJson : encryptAesFrame(Buffer.from(pongJson, "utf8"), entry.aesKey)
          );
          return;
        }
        bridge.send({ op: "recv", cid, payload: innerStr });
      },
      onClose: () => {
        if (entry.authTimeout) {
          clearTimeout(entry.authTimeout);
          entry.authTimeout = null;
        }
        const existed = clients.delete(cid);
        if (existed && entry.opened) {
          bridge.send({ op: "close", cid });
        }
      },
    });
    entry.ws = ws;
    clients.set(cid, entry);
  });

  // ---------------- HTTP Edge Server (Optional) ----------------
  function proxyHttpToCore(req, res, bodyBuf, extraHeaders = {}) {
    const headers = { ...req.headers, ...extraHeaders };
    headers["host"] = `${cfg.coreHttpHost}:${cfg.coreHttpPort}`;
    if (bodyBuf !== null) {
      headers["content-length"] = String(bodyBuf.length);
      delete headers["transfer-encoding"];
    }
    const peerIp = (req.socket.remoteAddress || "127.0.0.1").replace(/^::ffff:/, "");
    const existingXff = headers["x-forwarded-for"];
    headers["x-forwarded-for"] = existingXff ? `${existingXff}, ${peerIp}` : peerIp;

    const upReq = http.request(
      {
        agent: coreAgent,
        host: cfg.coreHttpHost,
        port: cfg.coreHttpPort,
        method: req.method,
        path: req.url,
        headers,
      },
      (upRes) => {
        res.writeHead(upRes.statusCode || 502, upRes.headers);
        upRes.pipe(res);
      }
    );
    upReq.on("error", () => {
      if (!res.headersSent) res.writeHead(502);
      res.end("Bad Gateway");
    });
    if (bodyBuf !== null) {
      upReq.end(bodyBuf);
    } else {
      req.pipe(upReq);
    }
  }

  function send413AndDrain(req, res) {
    if (!res.headersSent) {
      res.writeHead(
        413,
        withSecurityHeaders({
          "Content-Type": "text/plain; charset=utf-8",
          "Content-Length": "17",
          "Connection": "close",
          "Access-Control-Allow-Origin": "*",
        })
      );
    }
    res.end("Payload Too Large");
    req.resume();
    const fallback = setTimeout(() => {
      try {
        if (!req.socket?.destroyed) req.socket?.destroy();
      } catch {}
    }, 2000).unref();
    res.once("finish", () => {
      clearTimeout(fallback);
      try {
        req.socket?.end();
      } catch {}
    });
  }

  const enableHttp = cfg.coreHttpPort > 0;
  const httpEdgeServer = enableHttp
      ? createWebServer((req, res) => {
          // 1. Hot local cache for GET /get_rsa_pub
          if (req.method === "GET" && req.url === "/get_rsa_pub" && pubCache.buf) {
            res.writeHead(
              200,
              withSecurityHeaders({
                "Content-Type": "application/x-pem-file",
                "Cache-Control": "public, max-age=300",
                "Access-Control-Allow-Origin": "*",
                "Content-Length": String(pubCache.buf.length),
              })
            );
            res.end(pubCache.buf);
            return;
          }

          // 2. Short 2s edge cache for GET /info
          if (req.method === "GET" && req.url === "/info") {
            const now = Date.now();
            if (infoCache.body && now - infoCache.ts < 2000) {
              res.writeHead(
                infoCache.status,
                withSecurityHeaders({
                  "Content-Type": "application/json",
                  "Cache-Control": "public, max-age=2",
                  "Access-Control-Allow-Origin": "*",
                  "Content-Length": String(infoCache.body.length),
                })
              );
              res.end(infoCache.body);
              return;
            }
            const up = http.request(
              {
                agent: coreAgent,
                host: cfg.coreHttpHost,
                port: cfg.coreHttpPort,
                method: "GET",
                path: "/info",
              },
              (upRes) => {
                const chunks = [];
                upRes.on("data", (c) => chunks.push(c));
                upRes.on("end", () => {
                  const full = Buffer.concat(chunks);
                  if (upRes.statusCode === 200) {
                    infoCache = { ts: Date.now(), status: 200, body: full };
                  }
                  res.writeHead(upRes.statusCode || 200, withSecurityHeaders(upRes.headers));
                  res.end(full);
                });
              }
            );
            up.on("error", () => {
              if (!res.headersSent) res.writeHead(502);
              res.end("Bad Gateway");
            });
            up.end();
            return;
          }

          // 3. Encrypted JSON POST envelope termination in C++ OpenSSL
          const ctype = String(req.headers["content-type"] || "").toLowerCase();
          if (
            req.method === "POST" &&
            cfg.coreHttpPort > 0 &&
            (ctype.includes("application/json") || !ctype) &&
            req.headers["x-tf-plaintext"] !== "1" &&
            cfg.bridgeSecret
          ) {
            const maxBody = cfg.maxHttpBody;
            const rawCl = Number(req.headers["content-length"]);
            if (Number.isFinite(rawCl) && rawCl > maxBody) {
              send413AndDrain(req, res);
              return;
            }
            const chunks = [];
            let total = 0;
            let aborted = false;
            req.on("data", (c) => {
              if (aborted) return;
              total += c.length;
              if (total > maxBody) {
                aborted = true;
                chunks.length = 0;
                send413AndDrain(req, res);
                return;
              }
              chunks.push(c);
            });
            req.on("end", () => {
              if (aborted) return;
              const rawBody = Buffer.concat(chunks);
              let env;
              try {
                env = JSON.parse(rawBody.toString("utf8"));
              } catch {
                proxyHttpToCore(req, res, rawBody);
                return;
              }
              if (
                !env ||
                typeof env !== "object" ||
                typeof env.iv !== "string" ||
                typeof env.key !== "string" ||
                typeof env.content !== "string"
              ) {
                proxyHttpToCore(req, res, rawBody);
                return;
              }
              let aesKey, plainReq;
              try {
                const wrapped = Buffer.from(env.key, "base64");
                if (wrapped.length !== rsaKeyBytes) throw new Error("bad key len");
                aesKey = decryptRsaOaepSha256(rsaPrivKey, wrapped);
                if (aesKey.length !== 16 && aesKey.length !== 24 && aesKey.length !== 32) {
                  throw new Error("bad aes len");
                }
                plainReq = decryptAesPayload(env.iv, env.content, aesKey);
              } catch {
                res.writeHead(200, {
                  "Content-Type": "text/html; charset=utf-8",
                  "Access-Control-Allow-Origin": "*",
                });
                res.end("Wrong Requests!");
                return;
              }

              const peerIp = (req.socket.remoteAddress || "127.0.0.1").replace(/^::ffff:/, "");
              const existingXff = req.headers["x-forwarded-for"];
              const fwdHeaders = {
                ...req.headers,
                host: `${cfg.coreHttpHost}:${cfg.coreHttpPort}`,
                "content-type": "application/json",
                "content-length": String(plainReq.length),
                "x-tf-plaintext": "1",
                "x-tf-edge-secret": cfg.bridgeSecret,
                "x-forwarded-for": existingXff ? `${existingXff}, ${peerIp}` : peerIp,
              };
              delete fwdHeaders["transfer-encoding"];

              const up = http.request(
                {
                  agent: coreAgent,
                  host: cfg.coreHttpHost,
                  port: cfg.coreHttpPort,
                  method: "POST",
                  path: req.url,
                  headers: fwdHeaders,
                },
                (upRes) => {
                  const respChunks = [];
                  upRes.on("data", (c) => respChunks.push(c));
                  upRes.on("end", () => {
                    const respBody = Buffer.concat(respChunks);
                    if (upRes.headers["x-tf-plaintext"] === "1") {
                      const encResp = encryptAesFrame(respBody, aesKey);
                      const outBuf = Buffer.from(encResp, "utf8");
                      res.writeHead(
                        upRes.statusCode || 200,
                        withSecurityHeaders({
                          "Content-Type": "application/json",
                          "Content-Length": String(outBuf.length),
                          "X-Content-Type-Options": "nosniff",
                          "Access-Control-Allow-Origin": "*",
                        })
                      );
                      res.end(outBuf);
                    } else {
                      const outHeaders = withSecurityHeaders(upRes.headers);
                      res.writeHead(upRes.statusCode || 200, outHeaders);
                      res.end(respBody);
                    }
                  });
                }
              );
              up.on("error", () => {
                if (!res.headersSent) res.writeHead(502);
                res.end("Bad Gateway");
              });
              up.end(plainReq);
            });
            return;
          }

          proxyHttpToCore(req, res, null);
        })
      : null;

  let boundWsPort = null;
  let boundHttpPort = enableHttp ? null : 0;

  const maybeNotifyReady = () => {
    if (boundWsPort !== null && boundHttpPort !== null) {
      if (cluster.isWorker) {
        process.send({ type: "ready", wsPort: boundWsPort, httpPort: boundHttpPort });
      } else {
        console.log(
          `GATEWAY_READY ${JSON.stringify({
            wsPort: boundWsPort,
            httpPort: boundHttpPort,
            workers: 1,
            maxHttpBody: cfg.maxHttpBody,
            tls: Boolean(tlsOpts),
          })}`
        );
      }
    }
  };

  wsHttpServer.listen(cfg.wsPort, cfg.bindHost, () => {
    boundWsPort = wsHttpServer.address().port;
    maybeNotifyReady();
  });

  if (httpEdgeServer) {
    httpEdgeServer.listen(cfg.httpPort, cfg.bindHost, () => {
      boundHttpPort = httpEdgeServer.address().port;
      maybeNotifyReady();
    });
  }

  const shutdown = () => {
    bridge.close();
    try { wsHttpServer.close(); } catch {}
    try { httpEdgeServer?.close(); } catch {}
    process.exit(0);
  };
  process.on("SIGTERM", shutdown);
  process.on("SIGINT", shutdown);
}

const rawArgs = parseArgs(process.argv.slice(2));
let coreConfigObj = { max_file_size: 73400320 };
if (rawArgs["core-config"]) {
  try {
    coreConfigObj = JSON.parse(fs.readFileSync(rawArgs["core-config"], "utf8"));
  } catch (err) {
    console.error(`Failed to read --core-config ${rawArgs["core-config"]}: ${err.message}`);
    process.exit(2);
  }
}
const explicitMaxBody =
  rawArgs["max-http-body"] !== undefined ? positiveInt(rawArgs["max-http-body"]) : null;
if (rawArgs["max-http-body"] !== undefined && explicitMaxBody === null) {
  console.error("Invalid --max-http-body: must be a positive integer");
  process.exit(2);
}
const tlsCert = rawArgs["tls-cert"] || "";
const tlsKey = rawArgs["tls-key"] || "";
if ((tlsCert && !tlsKey) || (!tlsCert && tlsKey)) {
  console.error("Both --tls-cert and --tls-key must be provided together");
  process.exit(2);
}
const cfg = {
  bindHost: rawArgs["bind-host"] || "127.0.0.1",
  wsPort: rawArgs["ws-port"] !== undefined ? Number(rawArgs["ws-port"]) : 0,
  httpPort: rawArgs["http-port"] !== undefined ? Number(rawArgs["http-port"]) : 0,
  coreBridgeHost: rawArgs["core-bridge-host"] || "127.0.0.1",
  coreBridgePort: Number(rawArgs["core-bridge-port"]),
  coreHttpHost: rawArgs["core-http-host"] || "127.0.0.1",
  coreHttpPort: rawArgs["core-http-port"] !== undefined ? Number(rawArgs["core-http-port"]) : 0,
  rsaPriv: rawArgs["rsa-priv"],
  rsaPub: rawArgs["rsa-pub"] || "",
  bridgeSecret: rawArgs["bridge-secret"] || "",
  workers: Math.max(1, Number(rawArgs["workers"] || Math.min(4, os.cpus().length))),
  maxWriteBuffer: Number(rawArgs["max-write-buffer"] || 2 * 1024 * 1024),
  maxHttpBody: explicitMaxBody !== null ? explicitMaxBody : computeMaxHttpBody(coreConfigObj),
  tlsCert,
  tlsKey,
  allowPlaintext: rawArgs["allow-plaintext"] === "true",
};

if (!cfg.coreBridgePort || !cfg.rsaPriv) {
  console.error("Missing --core-bridge-port or --rsa-priv");
  process.exit(2);
}

if (cluster.isPrimary && cfg.workers > 1) {
  let readyCount = 0;
  let announced = false;
  let finalWsPort = null;
  let finalHttpPort = null;

  for (let i = 0; i < cfg.workers; i++) {
    const w = cluster.fork();
    w.on("message", (msg) => {
      if (msg && msg.type === "ready") {
        readyCount++;
        finalWsPort = msg.wsPort;
        finalHttpPort = msg.httpPort;
        if (!announced && readyCount >= cfg.workers) {
          announced = true;
          console.log(
            `GATEWAY_READY ${JSON.stringify({
              wsPort: finalWsPort,
              httpPort: finalHttpPort,
              workers: cfg.workers,
              maxHttpBody: cfg.maxHttpBody,
              tls: Boolean(cfg.tlsCert && cfg.tlsKey),
            })}`
          );
        }
      }
    });
  }

  const shutdownAll = () => {
    for (const id of Object.keys(cluster.workers)) {
      cluster.workers[id]?.kill("SIGTERM");
    }
    process.exit(0);
  };
  process.on("SIGTERM", shutdownAll);
  process.on("SIGINT", shutdownAll);
} else {
  startWorker(cfg);
}
