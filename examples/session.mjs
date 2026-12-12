import { fileURLToPath } from "node:url";
import { start } from "../bindings/js/session-starter.js";

const images = ["desktop.png", "mobile.png"].map(name => fileURLToPath(new URL("./review/"+name,import.meta.url)));
await start([...images, ...process.argv.slice(2)]);
