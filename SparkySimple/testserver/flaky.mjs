// A bad connection: passes requests on to the test server, and can be told to
// lose them. GET /_mode/<mode> chooses:
//   ok       everything works
//   lost     the server gets the request, but the answer never comes back
//   down     nothing gets through
//   refused  the next chat message is lost as above, and then a proxy says 403
//   busy     answers under way get a 503
import { createServer, request } from 'node:http';

const port = Number(process.env.FLAKY_PORT ?? 4023);
const target = Number(process.env.SPARKY_TEST_PORT ?? 3910);
let mode = 'ok';

createServer((req, res) => {
  // On a connection used before, curl sends a lost request again by itself.
  res.setHeader('connection', 'close');
  if (req.url.startsWith('/_mode/')) {
    mode = req.url.slice('/_mode/'.length);
    return res.end(mode);
  }
  const posts = req.method === 'POST' && req.url === '/api/chat/stream';
  const isTurn = req.url.startsWith('/api/chat/turns/');
  if (mode === 'down') return req.socket.destroy();
  if (mode === 'refused' && isTurn) return res.writeHead(403).end('{}');
  if (mode === 'busy' && isTurn && req.method === 'GET')
    return res.writeHead(503).end();
  const isLost = mode === 'lost' || (mode === 'refused' && posts);
  const onward = request(
    {
      host: '127.0.0.1',
      port: target,
      path: req.url,
      method: req.method,
      headers: req.headers,
    },
    (answer) => {
      if (isLost) {
        answer.resume();
        return answer.on('end', () => req.socket.destroy());
      }
      res.writeHead(answer.statusCode, {
        ...answer.headers,
        connection: 'close',
      });
      answer.on('data', (chunk) => {
        // Cuts an answer that is under way.
        if (mode === 'down' || mode === 'busy') {
          answer.resume();
          return req.socket.destroy();
        }
        res.write(chunk);
      });
      answer.on('end', () => res.end());
    }
  );
  onward.on('error', () => req.socket.destroy());
  req.pipe(onward);
}).listen(port, '127.0.0.1');
