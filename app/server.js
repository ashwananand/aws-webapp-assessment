// Minimal placeholder app so the infrastructure can be deployed and tested
// end-to-end. Replace with the real application.
const http = require("http");
const os = require("os");

const port = Number(process.env.PORT || 8080);
let shuttingDown = false;

const server = http.createServer((req, res) => {
  if (req.url === "/health") {
    // Return 503 while draining so the ALB stops sending new requests.
    res.writeHead(shuttingDown ? 503 : 200, { "Content-Type": "application/json" });
    return res.end(JSON.stringify({ status: shuttingDown ? "draining" : "ok" }));
  }
  res.writeHead(200, { "Content-Type": "text/html" });
  res.end(`<h1>Hello v2 from ${os.hostname()}</h1><p>env: ${process.env.APP_ENV || "local"}</p>`);
});

server.listen(port, () => console.log(`listening on ${port}`));

// Graceful shutdown: finish in-flight requests when the instance is replaced.
process.on("SIGTERM", () => {
  shuttingDown = true;
  setTimeout(() => server.close(() => process.exit(0)), 15000);
});