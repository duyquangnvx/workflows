#!/usr/bin/env node
import "@fixture/agent-cli-helper";
import { createCli } from "@duyquangnvx/agentcli";

const cli = createCli({ name: "agent-cli", packageFrom: import.meta.url, commands: {} });

await cli.main();
