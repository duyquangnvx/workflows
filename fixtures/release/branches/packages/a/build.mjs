import { mkdir, writeFile } from "node:fs/promises";

await mkdir("lib", { recursive: true });
await writeFile("lib/index.js", "export const answer = 42;\n");
