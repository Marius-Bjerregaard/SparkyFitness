// A stand-in for Cloudflare Access in front of the test server. It lets through
// a request with the right key, or a browser that has logged in, and answers
// the rest as Access does: a browser is sent to log in, and a wrong key gets a
// page saying no.
import { createServer, request } from "node:http";

const port = Number(process.env.MOCK_ACCESS_PORT ?? 4024);
const target = Number(process.env.SPARKY_TEST_PORT ?? 3910);
const login = "/cdn-cgi/access/login/test";

createServer((req, res) => {
  const url = new URL(req.url, "http://localhost");
  const back = url.searchParams.get("redirect_url") ?? "/";
  if (url.pathname === login) {
    res.writeHead(200, { "content-type": "text/html" });
    const next = `/cdn-cgi/access/callback?redirect_url=${encodeURIComponent(back)}`;
    return res.end(`<a href="${next}">Log ind</a>`);
  }
  if (url.pathname === "/cdn-cgi/access/callback") {
    res.writeHead(302, {
      // Always a page here: "/./" is "/", and no other host can follow it.
      location: `/./${back.replace(/^\/+/, "")}`,
      "set-cookie": "CF_Authorization=ok; Path=/; HttpOnly",
    });
    return res.end();
  }
  const id = req.headers["cf-access-client-id"];
  const isKnown =
    id === "app.access" &&
    req.headers["cf-access-client-secret"] === "cfast_secret";
  if (id && !isKnown) {
    res.writeHead(403, { "content-type": "text/html" });
    return res.end("<h1>Forbidden</h1>");
  }
  if (!id && !/CF_Authorization=ok/.test(req.headers.cookie ?? "")) {
    const to = `${login}?redirect_url=${encodeURIComponent(req.url)}`;
    res.writeHead(302, { location: to });
    return res.end();
  }
  // Access keeps the key to itself.
  const headers = { ...req.headers };
  delete headers["cf-access-client-id"];
  delete headers["cf-access-client-secret"];
  const { method, url: path } = req;
  const onward = request(
    { host: "127.0.0.1", port: target, path, method, headers },
    (answer) => {
      res.writeHead(answer.statusCode, answer.headers);
      answer.pipe(res);
    },
  );
  onward.on("error", () => req.socket.destroy());
  req.pipe(onward);
}).listen(port, "127.0.0.1");
