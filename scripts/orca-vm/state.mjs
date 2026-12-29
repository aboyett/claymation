import fs from 'node:fs';

const [command, ...args] = process.argv.slice(2);

function readJson(file) {
  return JSON.parse(fs.readFileSync(file, 'utf8'));
}

function writeJson(file, value) {
  const tmp = `${file}.tmp.${process.pid}`;
  fs.writeFileSync(tmp, JSON.stringify(value, null, 2) + '\n');
  fs.renameSync(tmp, file);
}

function field(value, path) {
  let current = value;
  for (const key of path.split('.')) current = current?.[key];
  return current;
}

if (command === 'get') {
  const [file, key] = args;
  const value = readJson(file)[key];
  process.stdout.write(value == null ? '' : String(value));
} else if (command === 'field') {
  const [payload, path, fallback = ''] = args;
  let value = {};
  try { value = JSON.parse(payload || '{}'); } catch {}
  const result = field(value, path);
  process.stdout.write(result == null ? fallback : String(result));
} else if (command === 'name') {
  const raw = args[0] || '';
  process.stdout.write(raw.replace(/[^a-zA-Z0-9_.-]/g, '-').slice(0, 63));
} else if (command === 'metadata-get') {
  const [file, key] = args;
  const value = readJson(file)[key];
  process.stdout.write(value == null ? '' : String(value));
} else if (command === 'metadata-set') {
  const [file, host, port, hostKey] = args;
  writeJson(file, { host, port: Number(port), hostKey });
} else if (command === 'emit') {
  const [resourceId, port, projectRoot, username, host, identityFile] = args;
  process.stdout.write(JSON.stringify({
    schemaVersion: 1,
    connection: {
      type: 'ssh',
      projectRoot,
      target: {
        label: 'local-docker-ssh',
        host,
        port: Number(port),
        username,
        identityFile,
        identitiesOnly: true,
      },
    },
    userData: { provider: 'docker', resourceId },
  }));
} else {
  process.stderr.write(`Unknown state command: ${command}\n`);
  process.exit(2);
}
