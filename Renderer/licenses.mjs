import fs from 'node:fs';
import path from 'node:path';

const lock = JSON.parse(fs.readFileSync('package-lock.json', 'utf8'));
const notices = [];
for (const [location, info] of Object.entries(lock.packages)) {
  if (!location || info.dev) continue;
  const files = fs.readdirSync(location).filter(name => /^(license|licence|copying|notice)(\.|$)/i.test(name));
  if (!files.length) throw new Error(`No license file found for ${location}`);
  notices.push(`\n=== ${location} @ ${info.version} (${info.license}) ===\n`);
  for (const file of files) {
    const filename = path.join(location, file);
    if (fs.statSync(filename).isFile()) notices.push(fs.readFileSync(filename, 'utf8'));
  }
}
fs.writeFileSync('../Swifter/Resources/Markdown/THIRD-PARTY-NOTICES.txt', notices.join('\n'));
