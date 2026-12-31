// A stand-in for Tredy on a free local port. Writes its port to <dir>/port and each request to <dir>/log, one line
// each. Answers with what <dir>/bundle-status, <dir>/check-status and <dir>/check hold; an empty or missing file
// means the usual answer.
"use strict";
const fs = require("node:fs");
const http = require("node:http");
const path = require("node:path");

const dir = process.argv[2];
const read = (name, usual) => {
	const file = path.join(dir, name);
	return (fs.existsSync(file) && fs.readFileSync(file, "utf8").trim()) || usual;
};

const server = http.createServer((request, response) => {
	let body = "";
	request.on("data", chunk => (body += chunk));
	request.on("end", () => {
		const etag = request.headers["if-none-match"] ?? "";
		fs.appendFileSync(path.join(dir, "log"), `${request.method} ${request.url} ${etag} ${body}\n`);
		if (request.url === "/api/v1/policy/bundle") {
			const bundle = fs.readFileSync(path.join(__dirname, "bundle.json"), "utf8");
			const current = `"${JSON.parse(bundle).hash}"`;
			const status = Number(read("bundle-status", etag === current ? "304" : "200"));
			response.writeHead(status, { ETag: current });
			response.end(status === 200 ? bundle : "");
		} else if (request.url.endsWith("/check")) {
			response.writeHead(Number(read("check-status", "200")));
			response.end(read("check", "{}"));
		} else response.end('{"success":true}');
	});
});
server.listen(0, "127.0.0.1", () => fs.writeFileSync(path.join(dir, "port"), String(server.address().port)));
