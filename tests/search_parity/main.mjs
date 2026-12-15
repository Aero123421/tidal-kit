import { readFileSync } from "node:fs";
const { search } = await import(process.argv[2]);

const load = path => readFileSync(path, "latin1").split("\x1e").map(s => Buffer.from(s, "latin1"));
for (const row of await search(load("labels"), load("queries"), readFileSync(process.argv[3]))) console.log(row);
