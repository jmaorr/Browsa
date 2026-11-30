// Makes a throwaway RSA key for the end-to-end test, and serves its public half as a JWKS on a local port,
// standing in for Clerk's published keys. Usage: node keys.mjs <dir> <port>
// Also answers any other request (the Worker's DELETE /v1/users/<id> to "Clerk") with 200.
// Writes <dir>/key.pem (PKCS#1, for the Swift test to sign tokens with) and prints "ready" once serving.
import { generateKeyPairSync } from "node:crypto";
import { writeFileSync } from "node:fs";
import { createServer } from "node:http";

const [dir, port] = process.argv.slice(2);
const { publicKey, privateKey } = generateKeyPairSync("rsa", { modulusLength: 2048 });
writeFileSync(`${dir}/key.pem`, privateKey.export({ type: "pkcs1", format: "pem" }));
const jwk = { ...publicKey.export({ format: "jwk" }), kid: "e2e", alg: "RS256", use: "sig" };
const body = JSON.stringify({ keys: [jwk] });
createServer((req, res) => {
  res.writeHead(200, { "Content-Type": "application/json" });
  res.end(body);
}).listen(Number(port), "127.0.0.1", () => console.log("ready"));
