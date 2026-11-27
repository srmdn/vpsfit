// Vaultwarden fixture: register users and seed each vault with items and one
// attachment through the server REST API.
//
// The modern Bitwarden CLI no longer has `bw register` and refuses plain-HTTP
// servers, so this script implements the documented Bitwarden crypto directly
// with node:crypto:
//   - PBKDF2-SHA256 master key, HKDF-expanded enc/mac keys
//   - random 64-byte user key and RSA-2048 key pair, AES-256-CBC + HMAC-SHA256
//   - EncString format "2.<iv>|<ct>|<mac>"
// Registration follows vaultwarden 1.37's identity flow: request a token
// (no SMTP, so the token comes back in the response), then finish. The
// instance runs with SIGNUPS_VERIFY=false because there is no mail server.
// Ciphers and the attachment are stored exactly as a client would store them.
const crypto = require('node:crypto');

const url = (process.env.VW_URL || 'http://127.0.0.1:8080').replace(/\/$/, '');
const pass = process.env.VW_PASS || 'vpsfit-fixture-only';
const userCount = Number(process.env.VW_USERS || 3);
const itemsPerUser = Number(process.env.VW_ITEMS || 50);
const attachmentCount = Number(process.env.VW_ATTACHMENTS || 1);
const attachmentBytes = Number(process.env.VW_ATTACHMENT_BYTES || 1048576);
const kdfIterations = 600000;

const b64 = (buf) => Buffer.from(buf).toString('base64');

function hkdfExpand(prk, info) {
  // Bitwarden expands a single 32-byte block per purpose; no HKDF extract.
  return crypto
    .createHmac('sha256', prk)
    .update(Buffer.concat([Buffer.from(info, 'utf8'), Buffer.from([1])]))
    .digest();
}

function encrypt(plaintext, key) {
  const iv = crypto.randomBytes(16);
  const cipher = crypto.createCipheriv('aes-256-cbc', key.subarray(0, 32), iv);
  const ct = Buffer.concat([cipher.update(plaintext), cipher.final()]);
  const mac = crypto.createHmac('sha256', key.subarray(32, 64)).update(Buffer.concat([iv, ct])).digest();
  return `2.${b64(iv)}|${b64(ct)}|${b64(mac)}`;
}

// Attachment payload format: iv || ciphertext || mac, no EncString prefix.
function encryptBytes(plaintext, key) {
  const iv = crypto.randomBytes(16);
  const cipher = crypto.createCipheriv('aes-256-cbc', key.subarray(0, 32), iv);
  const ct = Buffer.concat([cipher.update(plaintext), cipher.final()]);
  const mac = crypto.createHmac('sha256', key.subarray(32, 64)).update(Buffer.concat([iv, ct])).digest();
  return Buffer.concat([iv, ct, mac]);
}

async function request(path, { method = 'POST', token, body, form, headers = {} } = {}) {
  const h = { ...headers };
  if (token) h.Authorization = `Bearer ${token}`;
  let payload = form ?? body;
  if (body !== undefined && !form) {
    h['Content-Type'] = 'application/json';
    payload = JSON.stringify(body);
  }
  const res = await fetch(url + path, { method, headers: h, body: payload === undefined ? undefined : payload });
  const text = await res.text();
  if (!res.ok) throw new Error(`${method} ${path}: HTTP ${res.status} ${text.slice(0, 300)}`);
  return text ? JSON.parse(text) : null;
}

async function register(email, name) {
  const masterKey = crypto.pbkdf2Sync(pass, email.toLowerCase(), kdfIterations, 32, 'sha256');
  const masterPasswordHash = b64(crypto.pbkdf2Sync(masterKey, pass, 1, 32, 'sha256'));
  const encKey = hkdfExpand(masterKey, 'enc');
  const macKey = hkdfExpand(masterKey, 'mac');
  const userKey = crypto.randomBytes(64);
  const { publicKey, privateKey } = crypto.generateKeyPairSync('rsa', {
    modulusLength: 2048,
    publicKeyEncoding: { type: 'spki', format: 'der' },
    privateKeyEncoding: { type: 'pkcs8', format: 'der' },
  });

  const verifyToken = await request('/identity/accounts/register/send-verification-email', {
    body: { email, name },
    headers: { Accept: 'application/json' },
  });
  await request('/identity/accounts/register/finish', {
    body: {
      email,
      masterPasswordHash,
      masterPasswordHint: null,
      key: encrypt(userKey, Buffer.concat([encKey, macKey])),
      keys: { publicKey: b64(publicKey), encryptedPrivateKey: encrypt(privateKey, userKey) },
      kdf: 0,
      kdfIterations,
      emailVerificationToken: verifyToken,
    },
  });
  return userKey;
}

async function login(email, masterPasswordHash) {
  const body = new URLSearchParams({
    grant_type: 'password',
    username: email,
    password: masterPasswordHash,
    scope: 'api offline_access',
    client_id: 'cli',
    deviceType: '10',
    deviceIdentifier: crypto.randomUUID(),
    deviceName: 'vpsfit-fixture',
  });
  const res = await fetch(`${url}/identity/connect/token`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body,
  });
  const text = await res.text();
  if (!res.ok) throw new Error(`login ${email}: HTTP ${res.status} ${text.slice(0, 300)}`);
  return JSON.parse(text).access_token;
}function itemFor(user, n) {
  const kind = n % 10;
  const title = `Fixture item ${user}-${String(n).padStart(3, '0')}`;
  const notes = `Seeded fixture item ${n} for user ${user}.`;
  if (kind < 6) {
    return {
      type: 1,
      name: title,
      notes,
      favorite: false,
      reprompt: 0,
      fields: [],
      login: {
        uris: [{ match: null, uri: `https://example.com/${user}/${n}` }],
        username: `user${user}-${n}`,
        password: `fixture-password-${n}`,
      },
    };
  }
  if (kind < 8) {
    return { type: 2, name: title, notes, favorite: false, reprompt: 0, secureNote: { type: 0 } };
  }
  if (kind === 8) {
    return {
      type: 3,
      name: title,
      notes,
      favorite: false,
      reprompt: 0,
      card: {
        cardholderName: `Fixture User ${user}`,
        brand: 'Visa',
        number: '4111111111111111',
        expMonth: '12',
        expYear: '2030',
        code: '123',
      },
    };
  }
  return {
    type: 4,
    name: title,
    notes,
    favorite: false,
    reprompt: 0,
    identity: {
      title: 'Mr',
      firstName: 'Fixture',
      lastName: `User ${user}`,
      address1: '1 Example Street',
      city: 'Jakarta',
      state: 'DKI',
      postalCode: '10000',
      country: 'ID',
      email: `user${user}@example.com`,
      phone: '+620000000000',
    },
  };
}

function encryptItem(item, userKey, userId) {
  const out = { ...item, encryptedFor: userId };
  out.name = encrypt(Buffer.from(item.name), userKey);
  out.notes = encrypt(Buffer.from(item.notes), userKey);
  if (item.login) {
    out.login = {
      ...item.login,
      username: encrypt(Buffer.from(item.login.username), userKey),
      password: encrypt(Buffer.from(item.login.password), userKey),
      uris: item.login.uris.map((u) => ({ ...u, uri: encrypt(Buffer.from(u.uri), userKey) })),
    };
  }
  for (const section of ['card', 'identity']) {
    if (!item[section]) continue;
    out[section] = {};
    for (const [k, v] of Object.entries(item[section])) {
      out[section][k] = encrypt(Buffer.from(String(v)), userKey);
    }
  }
  return out;
}

async function seedAttachment(cipherId, userKey, token) {
  const attachmentKey = crypto.randomBytes(64);
  const encryptedKey = encrypt(attachmentKey, userKey);
  const encryptedName = encrypt(Buffer.from('fixture-attachment.bin'), userKey);
  const data = encryptBytes(Buffer.alloc(attachmentBytes, 0x61), attachmentKey);
  const form = new FormData();
  form.append('key', encryptedKey);
  form.append('data', new Blob([data]), encryptedName);
  await request(`/api/ciphers/${cipherId}/attachment`, { token, form });
}

(async () => {
  for (let u = 1; u <= userCount; u++) {
    const email = `user${u}@example.com`;
    const userKey = await register(email, `Fixture User ${u}`);
    const masterKey = crypto.pbkdf2Sync(pass, email.toLowerCase(), kdfIterations, 32, 'sha256');
    const masterPasswordHash = b64(crypto.pbkdf2Sync(masterKey, pass, 1, 32, 'sha256'));
    const token = await login(email, masterPasswordHash);
    const profile = await request('/api/accounts/profile', { method: 'GET', token });

    let firstId = null;
    for (let n = 1; n <= itemsPerUser; n++) {
      const cipher = await request('/api/ciphers', {
        token,
        body: encryptItem(itemFor(u, n), userKey, profile.id),
      });
      if (!firstId) firstId = cipher.id;
    }
    for (let a = 0; a < attachmentCount; a++) {
      await seedAttachment(firstId, userKey, token);
    }
    console.log(`user ${u}: ${itemsPerUser} items, ${attachmentCount} attachment(s)`);
  }
})().catch((err) => {
  console.error(err.message || err);
  process.exit(1);
});
