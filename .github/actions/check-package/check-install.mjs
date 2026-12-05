import { checkInstall } from "@duyquangnvx/agentcli/testkit";

try {
  checkInstall(process.argv[2]);
} catch (error) {
  console.error(error instanceof Error ? error.message : String(error));
  process.exitCode = 1;
}
