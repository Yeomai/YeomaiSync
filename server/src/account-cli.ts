import { loadConfig } from "./config.js";
import { openDatabase } from "./db.js";
import { setAccount } from "./auth.js";

async function main(): Promise<void> {
  const [command, username, passwordArgument] = process.argv.slice(2);
  const password = passwordArgument ?? process.env.YEO_ACCOUNT_PASSWORD;
  if (command !== "set" || !username || !password) {
    console.error("Usage: npm run account -- set <username> <password>");
    process.exitCode = 1;
    return;
  }
  const db = openDatabase(loadConfig().dataDir);
  try {
    await setAccount(db, username, password);
    console.log(`Account "${username}" configured.`);
  } finally {
    db.close();
  }
}

main().catch((error) => {
  console.error(error instanceof Error ? error.message : error);
  process.exit(1);
});

