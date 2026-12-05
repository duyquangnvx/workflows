#!/usr/bin/env node
import { createCli } from "@duyquangnvx/agentcli";

const cli = createCli({ name: "agent-cli", packageFrom: import.meta.url, commands: {} });

await cli.main();
