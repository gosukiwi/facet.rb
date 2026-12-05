import express from "express";
import { DatabaseSync } from "node:sqlite";

const database = new DatabaseSync(process.argv[2]);
database.exec(`
  PRAGMA auto_vacuum = NONE;
  PRAGMA journal_mode = WAL;
  PRAGMA synchronous = FULL;
  PRAGMA checkpoint_fullfsync = ON;
  CREATE TABLE writes (id INTEGER PRIMARY KEY, body TEXT NOT NULL);
`);
const insert = database.prepare("INSERT INTO writes (body) VALUES (?)");

const app = express();
app.disable("x-powered-by");
app.disable("etag");
app.use((_request, response, next) => {
  response.sendDate = false;
  response.set("X-Content-Type-Options", "nosniff");
  next();
});

app.get("/hello", (_request, response) => {
  response.status(200).type("text/plain").send("hello\n");
});

app.post("/writes", (request, response, next) => {
  if (request.get("Origin") !== `http://${request.get("Host")}`) {
    return response.sendStatus(403);
  }
  next();
}, express.urlencoded({ extended: false, limit: 65536 }), (request, response) => {
  insert.run(request.body.body ?? "");
  response.status(201).type("text/plain").send("saved\n");
});

const server = app.listen(0, "127.0.0.1", () => {
  const { version } = database.prepare("SELECT sqlite_version() AS version").get();
  console.log(`SQLite ${version}`);
  const { checkpoint_fullfsync } = database.prepare("PRAGMA checkpoint_fullfsync").get();
  console.log(`SQLite checkpoint_fullfsync=${checkpoint_fullfsync}`);
  console.log(`Express at http://127.0.0.1:${server.address().port}`);
});
server.maxRequestsPerSocket = 1000;
