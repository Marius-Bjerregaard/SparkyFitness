// Stand-ins for what the other ways to log in need: a sign-in provider such as
// Pocket ID, a mail server for e-mailed codes, and a few helpers for the tests.
// Usage: node mock-login.mjs <folder with key.pem and cert.pem>
import http from "node:http";
import https from "node:https";
import net from "node:net";
import crypto from "node:crypto";
import { readFileSync } from "node:fs";

const dir = process.argv[2];
const port = Number(process.env.MOCK_LOGIN_PORT ?? 4020);
const issuer = `https://localhost:${port + 1}`;
const cert = readFileSync(`${dir}/cert.pem`);

// --- The provider. Its page has one button, where Pocket ID asks for a passkey.
const { publicKey, privateKey } = crypto.generateKeyPairSync("rsa", {
  modulusLength: 2048,
});
const jwk = {
  ...publicKey.export({ format: "jwk" }),
  kid: "k1",
  alg: "RS256",
  use: "sig",
};
const part = (value) =>
  Buffer.from(JSON.stringify(value)).toString("base64url");
const person = {
  sub: "sso-1",
  email: "sso@example.com",
  email_verified: true,
  name: "Sso Test",
};
const nonces = new Map();

const read = async (stream) => {
  let text = "";
  for await (const chunk of stream) text += chunk;
  return text;
};

https
  .createServer({ key: readFileSync(`${dir}/key.pem`), cert }, async (q, r) => {
    const url = new URL(q.url, issuer);
    const json = (value) => {
      r.setHeader("content-type", "application/json");
      r.end(JSON.stringify(value));
    };
    switch (url.pathname) {
      case "/.well-known/openid-configuration":
        return json({
          issuer,
          authorization_endpoint: `${issuer}/authorize`,
          token_endpoint: `${issuer}/token`,
          userinfo_endpoint: `${issuer}/userinfo`,
          jwks_uri: `${issuer}/jwks`,
          response_types_supported: ["code"],
          subject_types_supported: ["public"],
          id_token_signing_alg_values_supported: ["RS256"],
          token_endpoint_auth_methods_supported: ["client_secret_post"],
          scopes_supported: ["openid", "email", "profile"],
        });
      case "/jwks":
        return json({ keys: [jwk] });
      case "/userinfo":
        return json(person);
      case "/authorize": {
        const code = crypto.randomUUID();
        nonces.set(code, url.searchParams.get("nonce") ?? undefined);
        const back = new URL(url.searchParams.get("redirect_uri"));
        back.searchParams.set("code", code);
        back.searchParams.set("state", url.searchParams.get("state"));
        r.setHeader("content-type", "text/html; charset=utf-8");
        return r.end(
          '<meta name="viewport" content="width=device-width">' +
            '<body style="font: 20px system-ui; text-align: center; padding: 30vh 1em">' +
            `<h1>Prøve-ID</h1><p><a href="${back.href.replaceAll("&", "&amp;")}">Log ind som Sso Test</a>`,
        );
      }
      case "/token": {
        const code = new URLSearchParams(await read(q)).get("code");
        const now = Math.floor(Date.now() / 1000);
        const body = `${part({ alg: "RS256", kid: "k1", typ: "JWT" })}.${part({
          iss: issuer,
          aud: "sparky",
          iat: now,
          exp: now + 600,
          nonce: nonces.get(code),
          ...person,
        })}`;
        const signature = crypto.sign("sha256", Buffer.from(body), privateKey);
        return json({
          access_token: "access",
          token_type: "Bearer",
          expires_in: 600,
          id_token: `${body}.${signature.toString("base64url")}`,
        });
      }
      default:
        r.statusCode = 404;
        return r.end();
    }
  })
  .listen(port + 1);

// --- The mail server keeps the latest mail and sends nothing on.
let mail = "";
net
  .createServer((socket) => {
    let inData = false;
    let buffer = "";
    const say = (line) => socket.write(`${line}\r\n`);
    socket.on("error", () => {});
    socket.on("data", (chunk) => {
      buffer += chunk;
      for (;;) {
        const end = buffer.indexOf(inData ? "\r\n.\r\n" : "\r\n");
        if (end < 0) return;
        const text = buffer.slice(0, end);
        buffer = buffer.slice(end + (inData ? 5 : 2));
        if (inData) {
          mail = text;
          inData = false;
          say("250 OK");
        } else if (/^EHLO/i.test(text)) say("250-mock\r\n250 AUTH PLAIN");
        else if (/^AUTH/i.test(text)) say("235 OK");
        else if (/^DATA/i.test(text)) {
          inData = true;
          say("354 Go on");
        } else if (/^QUIT/i.test(text)) {
          say("221 Bye");
          return socket.end();
        } else say("250 OK");
      }
    });
    say("220 mock");
  })
  .listen(port + 2, "127.0.0.1");

// --- Helpers for the tests.
function totp(secret) {
  const bits = [...secret.replace(/=+$/, "").toUpperCase()]
    .map((c) =>
      "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"
        .indexOf(c)
        .toString(2)
        .padStart(5, "0"),
    )
    .join("");
  const key = Buffer.from(
    bits.match(/.{8}/g).map((byte) => Number.parseInt(byte, 2)),
  );
  const time = Buffer.alloc(8);
  time.writeBigUInt64BE(BigInt(Math.floor(Date.now() / 30000)));
  const hash = crypto.createHmac("sha1", key).update(time).digest();
  const number = hash.readUInt32BE(hash.at(-1) & 15) & 0x7fffffff;
  return String(number % 1e6).padStart(6, "0");
}

/** Goes to an address on this machine as a browser does, and presses the
 * button on the way. */
async function browse(start) {
  const jar = new Map();
  let url = new URL(start);
  for (let step = 0; step < 10; step++) {
    if (!/^https?:$/.test(url.protocol)) return url.href;
    const cookies = (jar.get(url.host) ?? []).join("; ");
    const response = await new Promise((resolve, reject) =>
      (url.protocol === "https:" ? https : http)
        .get(
          {
            host: "127.0.0.1",
            servername: "localhost",
            port: url.port,
            path: url.pathname + url.search,
            ca: cert,
            headers: { host: url.host, ...(cookies && { cookie: cookies }) },
          },
          resolve,
        )
        .on("error", reject),
    );
    const set = (response.headers["set-cookie"] ?? []).map(
      (cookie) => cookie.split(";")[0],
    );
    jar.set(url.host, [...(jar.get(url.host) ?? []), ...set]);
    const body = await read(response);
    const next =
      response.headers.location ??
      body.match(/href="([^"]+)"/)?.[1].replaceAll("&amp;", "&");
    if (!next)
      return `stopped at ${url.pathname}: ${response.statusCode} ${body}`;
    url = new URL(next, url);
  }
  return "too many steps";
}

http
  .createServer(async (q, r) => {
    const url = new URL(q.url, "http://localhost");
    const value = url.searchParams.get("q") ?? "";
    const answer = {
      "/browse": () => browse(value),
      "/totp": () => totp(readFileSync(`${dir}/secret`, "utf8").trim()),
      "/mailed-code": () => mail.match(/\b\d{6}\b/)?.[0] ?? "",
      "/mail": () => mail,
    }[url.pathname];
    r.statusCode = answer ? 200 : 404;
    r.end(answer ? await Promise.resolve(answer()).catch(String) : "");
  })
  .listen(port, "127.0.0.1", () => console.log(`mock login on ${port}`));
