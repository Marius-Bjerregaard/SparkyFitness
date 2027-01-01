// Puts https in front of the test server, because a release build of the app
// refuses http addresses.
// Usage: node https.mjs <folder with key.pem and cert.pem>
import { readFileSync } from 'node:fs';
import { request } from 'node:http';
import { createServer } from 'node:https';

const dir = process.argv[2];
const port = Number(process.env.SPARKY_TEST_HTTPS_PORT ?? 3911);
const target = Number(process.env.SPARKY_TEST_PORT ?? 3910);

createServer(
  {
    key: readFileSync(`${dir}/key.pem`),
    cert: readFileSync(`${dir}/cert.pem`),
  },
  (req, res) => {
    const onward = request(
      {
        host: '127.0.0.1',
        port: target,
        path: req.url,
        method: req.method,
        headers: { ...req.headers, 'x-forwarded-proto': 'https' },
      },
      (answer) => {
        res.writeHead(answer.statusCode, answer.headers);
        answer.pipe(res);
      }
    );
    onward.on('error', () => req.socket.destroy());
    res.on('close', () => onward.destroy());
    req.pipe(onward);
  }
).listen(port, '127.0.0.1');
