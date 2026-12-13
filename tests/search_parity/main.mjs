import { readFileSync } from "node:fs";
import { search } from "./search.mts";

const load = path => readFileSync(path, "latin1").split("\x1e").map(s => Buffer.from(s, "latin1"));
await search(load("labels"), load("queries"), readFileSync(process.argv[2]));
