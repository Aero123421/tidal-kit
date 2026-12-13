import { readFileSync } from "node:fs";
const { run } = await import(process.argv[2]);
for (const record of await run(readFileSync(process.argv[3]))) {
  process.stdout.write(record);
  process.stdout.write("\0");
}
