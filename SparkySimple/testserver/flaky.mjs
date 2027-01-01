// A bad connection: passes requests on to the test server, and can be told to
// lose them. GET /_mode/<mode> chooses:
//   ok       everything works
//   lost     the server gets the chat message, but the answer never comes back
//   down     nothing gets through
//   refused  as lost, and a proxy says 403 to anything about the answer
//   busy     answers under way get a 503
//   half     each answer also starts to save some food, and never says how it went
//   late     what an answer saved is told only when the answer ends
//   endless  as half, and a stopped answer never ends
import { createServer, request } from "node:http";

const port = Number(process.env.FLAKY_PORT ?? 4023);
const target = Number(process.env.SPARKY_TEST_PORT ?? 3910);
const modes = [
  "ok",
  "lost",
  "down",
  "refused",
  "busy",
  "half",
  "late",
  "endless",
];
let mode = "ok";

const openCall = `data: ${JSON.stringify({
  type: "tool-input-available",
  toolCallId: "open",
  toolName: "sparky_manage_food",
  input: { action: "log_food" },
})}\n\n`;

createServer((req, res) => {
  // On a connection used before, curl sends a lost request again by itself.
  res.setHeader("connection", "close");
  if (req.url.startsWith("/_mode/")) {
    const known = modes.find((name) => req.url === `/_mode/${name}`);
    mode = known ?? mode;
    return res.writeHead(known ? 200 : 404).end(known);
  }
  const posts = req.method === "POST" && req.url === "/api/chat/stream";
  const isTurn = req.url.startsWith("/api/chat/turns/");
  if (mode === "down") return req.socket.destroy();
  if (mode === "refused" && isTurn) return res.writeHead(403).end("{}");
  if (mode === "busy" && isTurn && req.method === "GET")
    return res.writeHead(503).end();
  const isLost = posts && (mode === "lost" || mode === "refused");
  const onward = request(
    {
      host: "127.0.0.1",
      port: target,
      path: req.url,
      method: req.method,
      headers: req.headers,
    },
    (answer) => {
      if (isLost) {
        answer.resume();
        return req.socket.destroy();
      }
      res.writeHead(answer.statusCode, {
        ...answer.headers,
        connection: "close",
      });
      const isHalf = posts && (mode === "half" || mode === "endless");
      const isEndless = mode === "endless";
      const isLate = posts && mode === "late";
      let rest = "";
      let held = "";
      answer.on("data", (chunk) => {
        if (isLate) {
          held += chunk;
          const at = held.indexOf('data: {"type":"tool-output-available"');
          if (at !== 0) res.write(at < 0 ? held : held.slice(0, at));
          held = at < 0 ? "" : held.slice(at);
          return;
        }
        if (isHalf) {
          const events = (rest + chunk).split("\n\n");
          rest = events.pop();
          for (const event of events) {
            if (isEndless && event.includes('"type":"abort"')) continue;
            if (event.includes('"type":"tool-output-available"'))
              res.write(openCall);
            res.write(event + "\n\n");
          }
          return;
        }
        // Cuts an answer that is under way.
        if (mode === "down" || mode === "busy") {
          answer.resume();
          return req.socket.destroy();
        }
        res.write(chunk);
      });
      answer.on("end", () => {
        if (!(isHalf && isEndless)) res.end(held + rest);
      });
    },
  );
  onward.on("error", () => req.socket.destroy());
  req.pipe(onward);
}).listen(port, "127.0.0.1");
