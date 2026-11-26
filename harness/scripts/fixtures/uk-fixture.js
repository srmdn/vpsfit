#!/usr/bin/env node
// vpsfit calibration fixture client for Uptime Kuma.
// Verified against louislam/uptime-kuma 1.23.17: the socket API is
// callback-based (setup(username, password, cb), login(data, cb), add(monitor, cb)),
// not event-based. Password must pass Uptime Kuma's strength check.
const { io } = require("socket.io-client");

const URL = process.env.UK_URL || "http://127.0.0.1:3001";
const SELF = process.env.UK_SELF_URL || `${URL}/`;
const USER = process.env.UK_USER || "calib";
const PASS = process.env.UK_PASS || "calib-only-2026";
const COUNT = Number(process.env.UK_MONITORS || "10");
const GAP_MS = Number(process.env.UK_GAP_MS || "6000");

const sock = io(URL, {
  transports: ["websocket"],
  reconnection: false,
  timeout: 15000,
});

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

function call(event, ...args) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error(`timeout: ${event}`)), 30000);
    sock.emit(event, ...args, (res) => {
      clearTimeout(timer);
      resolve(res);
    });
  });
}

function monitorPayload(name) {
  return {
    name,
    type: "http",
    url: SELF,
    method: "GET",
    interval: 60,
    retryInterval: 60,
    maxretries: 0,
    timeout: 10,
    active: true,
    upsideDown: false,
    accepted_statuscodes: ["200-299"],
    notificationIDList: {},
    kafkaProducerBrokers: [],
    kafkaProducerSaslOptions: {},
    parent: null,
    description: null,
    keyword: null,
    invertKeyword: false,
    maxredirects: 10,
    ignoreTls: false,
    expiryNotification: false,
    resendInterval: 0,
    httpBodyEncoding: "json",
    headers: "{}",
    body: null,
    dns_resolve_type: "A",
    dns_resolve_server: "1.1.1.1",
    docker_container: "",
    docker_host: null,
    proxyId: null,
    jsonPath: null,
    expectedValue: null,
  };
}

async function main() {
  await new Promise((resolve, reject) => {
    sock.on("connect", resolve);
    sock.on("connect_error", reject);
  });
  console.log(JSON.stringify({ step: "connected", url: URL }));

  const needSetup = await call("needSetup");
  console.log(JSON.stringify({ step: "needSetup", value: needSetup }));

  if (needSetup) {
    const res = await call("setup", USER, PASS);
    if (!res || res.ok !== true) {
      throw new Error(`setup failed: ${JSON.stringify(res)}`);
    }
    console.log(JSON.stringify({ step: "setup", ok: true, msg: res.msg }));
  }

  const login = await call("login", { username: USER, password: PASS, token: "" });
  if (!login || login.ok !== true) {
    throw new Error(`login failed: ${JSON.stringify(login)}`);
  }
  console.log(JSON.stringify({ step: "login", ok: true }));

  for (let i = 1; i <= COUNT; i++) {
    const res = await call("add", monitorPayload(`calib-${i}`));
    if (!res || res.ok !== true) {
      throw new Error(`add monitor ${i} failed: ${JSON.stringify(res)}`);
    }
    console.log(JSON.stringify({ step: "monitor", n: i, ok: true, id: res.monitorID }));
    if (i < COUNT) await sleep(GAP_MS);
  }

  sock.close();
  console.log(JSON.stringify({ step: "done", monitors: COUNT }));
}

main().catch((e) => {
  console.error(JSON.stringify({ ok: false, error: String(e.message) }));
  sock.close();
  process.exit(1);
});
