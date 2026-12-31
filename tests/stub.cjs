// A stand-in for Tredy on a free local port. Writes its port to <dir>/port, each request to <dir>/log, one line each,
// and each Authorization header to <dir>/auth. Answers with what these files in <dir> hold; an empty or missing file
// means the usual answer: bundle, bundle-status, bundle-etag, bundle-delay, check, check-status, check-delay (delays in ms).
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
		fs.appendFileSync(path.join(dir, "auth"), `${request.headers.authorization}\n`);
		if (request.url === "/api/v1/policy/bundle") {
			const usual = fs.readFileSync(path.join(__dirname, "bundle.json"), "utf8");
			const bundle = read("bundle", usual);
			const current = `"${read("bundle-etag", JSON.parse(usual).hash)}"`;
			const status = Number(read("bundle-status", etag === current ? "304" : "200"));
			setTimeout(() => {
				response.writeHead(status, { ETag: current });
				response.end(status === 200 ? bundle : "");
			}, Number(read("bundle-delay", "0")));
		} else if (request.url.endsWith("/check")) {
			setTimeout(() => {
				response.writeHead(Number(read("check-status", "200")));
				response.end(read("check", "{}"));
			}, Number(read("check-delay", "0")));
		} else response.end('{"success":true}');
	});
});
server.listen(0, "127.0.0.1", () => fs.writeFileSync(path.join(dir, "port"), String(server.address().port)));
