import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const repoRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const scriptsDir = path.join(repoRoot, 'scripts', 'orca-vm');

const hostKey = 'ssh-ed25519 AAAAFAKEHOSTKEY';
const otherHostKey = 'ssh-ed25519 OTHERKEY';
const oldHostKey = 'ssh-ed25519 OLDKEY';
const newHostKey = 'ssh-ed25519 NEWKEY';
const goneHostKey = 'ssh-ed25519 GONEKEY';

const fakeDocker = `#!/usr/bin/env node
const fs = require('fs');
const cfgPath = process.env.FAKE_DOCKER_CONFIG;
const logPath = process.env.FAKE_DOCKER_LOG;
const load = () => JSON.parse(fs.readFileSync(cfgPath, 'utf8'));
const save = cfg => fs.writeFileSync(cfgPath, JSON.stringify(cfg, null, 2));
const fail = msg => { if (msg) process.stderr.write(msg + '\\n'); process.exit(1); };
const args = process.argv.slice(2);
fs.appendFileSync(logPath, JSON.stringify(args) + '\\n');
const cfg = load();

function findContainer(ref) {
  for (const [id, c] of Object.entries(cfg.containers || {})) {
    if (id === ref || c.name === ref) return [id, c];
  }
  return null;
}
function findImage(ref) {
  if (cfg.images?.[ref]) return cfg.images[ref];
  for (const image of Object.values(cfg.images || {})) if (image.id === ref) return image;
  return null;
}
function optionValue(rest, name) {
  for (let i = 0; i < rest.length; i++) if (rest[i] === name) return rest[i + 1];
  return null;
}
function optionValues(rest, name) {
  const values = [];
  for (let i = 0; i < rest.length; i++) if (rest[i] === name) values.push(rest[i + 1]);
  return values;
}
function positionals(rest, valueFlags = []) {
  const pos = [];
  for (let i = 0; i < rest.length; i++) {
    if (valueFlags.includes(rest[i])) { i++; continue; }
    if (rest[i].startsWith('-')) continue;
    pos.push(rest[i]);
  }
  return pos;
}

if (args[0] === 'build') process.exit(0);
if (args[0] === 'image' && args[1] === 'inspect') {
  const rest = args.slice(2);
  const format = optionValue(rest, '--format') || '';
  const target = positionals(rest, ['--format'])[0];
  const image = findImage(target);
  if (!image) fail('No such image: ' + target);
  if (format === '{{.Id}}') process.stdout.write(image.id);
  else if (format.includes('org.orca.base-image-id')) process.stdout.write(image.labels?.['org.orca.base-image-id'] || '');
  else if (format.includes('Entrypoint')) process.stdout.write(JSON.stringify(image.entrypoint || []));
  process.exit(0);
}
if (args[0] === 'inspect') {
  const rest = args.slice(1);
  const format = optionValue(rest, '--format') || '';
  const target = positionals(rest, ['--format'])[0];
  if ((cfg.hideOnInspectOnce || []).includes(target)) {
    cfg.hideOnInspectOnce = cfg.hideOnInspectOnce.filter(item => item !== target);
    save(cfg);
    process.exit(1);
  }
  const found = findContainer(target);
  if (!found) process.exit(1);
  const [id, c] = found;
  if (format === '{{.Id}}') process.stdout.write(id);
  else if (format === '{{.State.Running}}') process.stdout.write(String(Boolean(c.running)));
  else process.stdout.write(JSON.stringify({ Id: id, Name: '/' + c.name }));
  process.exit(0);
}
if (args[0] === 'port') {
  if (args[2] !== '22/tcp') fail('unknown port ' + args[2]);
  const found = findContainer(args[1]);
  if (!found || !found[1].running || !found[1].port) fail('no public port');
  process.stdout.write(found[1].port + '\\n');
  process.exit(0);
}
if (args[0] === 'exec') {
  const rest = args.slice(1);
  let i = 0;
  while (i < rest.length && rest[i].startsWith('-')) {
    if (['-u', '-e', '-w', '--env', '--user', '--workdir'].includes(rest[i])) i++;
    i++;
  }
  const containerRef = rest[i];
  const found = findContainer(containerRef);
  if (!found || !found[1].running) fail('container is not running');
  const command = rest.slice(i + 1).join(' ');
  if (command.includes('/etc/ssh/ssh_host_ed25519_key.pub')) process.stdout.write(found[1].hostKey + '\\n');
  else if (command.includes('opencode auth list --format json')) {
    process.stdout.write(JSON.stringify([{ id: 'litellm', name: 'LocalLLM', connections: [{ label: 'LocalLLM', method: 'key' }] }]));
  } else if (command.includes('opencode auth import')) {
    fs.readFileSync(0, 'utf8');
  }
  process.exit(0);
}
if (args[0] === 'run') {
  const rest = args.slice(1);
  const name = optionValue(rest, '--name');
  const cidfile = optionValue(rest, '--cidfile');
  for (const c of Object.values(cfg.containers || {})) {
    if (c.name === name) fail('Conflict. The container name /' + name + ' is already in use');
  }
  const id = 'fake-cid-' + (cfg.nextId || 1);
  cfg.nextId = (cfg.nextId || 1) + 1;
  const port = '127.0.0.1:' + (cfg.nextPort || 45000);
  cfg.nextPort = (cfg.nextPort || 45000) + 1;
  cfg.containers = cfg.containers || {};
  cfg.containers[id] = { name, running: true, port, hostKey: '${hostKey}' };
  if (cidfile) fs.writeFileSync(cidfile, id);
  save(cfg);
  process.stdout.write(id + '\\n');
  process.exit(0);
}
if (args[0] === 'rm') {
  const rest = args.slice(1);
  const target = positionals(rest)[0];
  const found = findContainer(target);
  if (!found) fail('No such container: ' + target);
  delete cfg.containers[found[0]];
  save(cfg);
  process.exit(0);
}
if (args[0] === 'start') {
  const found = findContainer(args[1]);
  if (!found) fail('No such container');
  found[1].running = true;
  save(cfg);
  process.exit(0);
}
if (args[0] === 'stop') {
  const found = findContainer(args[1]);
  if (!found) fail('No such container');
  found[1].running = false;
  save(cfg);
  process.exit(0);
}
if (args[0] === 'commit') {
  const newId = 'sha256:committed-' + (cfg.nextCommit || 1);
  cfg.nextCommit = (cfg.nextCommit || 1) + 1;
  const changes = optionValues(args, '--change');
  const entrypointChange = changes.find(change => change.startsWith('ENTRYPOINT '));
  cfg.images = cfg.images || {};
  cfg.images[newId] = {
    id: newId,
    entrypoint: entrypointChange ? JSON.parse(entrypointChange.slice('ENTRYPOINT '.length)) : [],
    labels: {},
  };
  save(cfg);
  process.stdout.write(newId + '\\n');
  process.exit(0);
}
if (args[0] === 'tag') {
  const image = findImage(args[1]);
  if (!image) fail('No such image');
  cfg.images = cfg.images || {};
  cfg.images[args[2]] = image;
  save(cfg);
  process.exit(0);
}
if (args[0] === 'logs') {
  process.stdout.write((cfg.logs || '') + '\\n');
  process.exit(0);
}
fail('unsupported fake docker args: ' + args.join(' '));
`;

const fakeSsh = `#!/usr/bin/env node
process.exit(Number(process.env.FAKE_SSH_EXIT || 0));
`;

const fakeOpencode = `#!/usr/bin/env node
const fs = require('fs');
const args = process.argv.slice(2);
if (args[0] === 'auth' && args[1] === 'export' && args[2] === 'litellm') {
  process.stdout.write(JSON.stringify([{ id: 'cred-test', integrationID: 'litellm', label: 'LocalLLM', value: { type: 'key', key: 'test-key' } }]));
  process.exit(0);
}
process.stderr.write('unsupported fake opencode args: ' + args.join(' '));
process.exit(1);
`;

const fakeSleep = `#!/bin/sh
exit 0
`;

function baseState() {
  return {
    baseName: 'claymation',
    projectRoot: '/home/orca/claymation',
    repoUrl: 'https://example.test/claymation.git',
    pushRemoteUrl: 'https://example.test/claymation.git',
    repoRef: 'main',
    sshUser: 'orca',
    host: '127.0.0.1',
  };
}

function defaultDocker(overrides = {}) {
  return {
    images: {
      'orca-claymation-base:latest': { id: 'sha256:base' },
      'orca-claymation-auth:latest': { id: 'sha256:auth', labels: { 'org.orca.base-image-id': 'sha256:base' } },
    },
    containers: {},
    nextId: 1,
    nextPort: 45000,
    ...overrides,
  };
}

function makeSandbox(t, dockerConfig = defaultDocker(), state = baseState()) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'orca-vm-test-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const scripts = path.join(root, 'scripts', 'orca-vm');
  fs.mkdirSync(path.dirname(scripts), { recursive: true });
  fs.cpSync(scriptsDir, scripts, {
    recursive: true,
    filter: source => {
      const name = path.basename(source);
      return name !== 'orca-docker-ssh-key' && name !== 'orca-docker-ssh-key.pub';
    },
  });
  for (const file of fs.readdirSync(scripts)) {
    if (file.endsWith('.sh') || file === 'orca-docker-ssh-entrypoint') {
      fs.chmodSync(path.join(scripts, file), 0o755);
    }
  }
  fs.writeFileSync(path.join(scripts, 'docker-ssh-state.json'), JSON.stringify(state, null, 2));
  const home = path.join(root, 'home');
  fs.mkdirSync(path.join(home, '.ssh'), { recursive: true });
  fs.mkdirSync(path.join(home, '.cache', 'orca-docker-ssh'), { recursive: true });
  const bin = path.join(root, 'bin');
  fs.mkdirSync(bin, { recursive: true });
  fs.writeFileSync(path.join(bin, 'docker'), fakeDocker, { mode: 0o755 });
  fs.writeFileSync(path.join(bin, 'ssh'), fakeSsh, { mode: 0o755 });
  fs.writeFileSync(path.join(bin, 'opencode'), fakeOpencode, { mode: 0o755 });
  fs.writeFileSync(path.join(bin, 'sleep'), fakeSleep, { mode: 0o755 });
  const dockerConfigPath = path.join(root, 'docker.json');
  fs.writeFileSync(dockerConfigPath, JSON.stringify(dockerConfig, null, 2));
  const dockerLog = path.join(root, 'docker.log');
  const env = {
    PATH: `${bin}:${process.env.PATH}`,
    HOME: home,
    LANG: process.env.LANG || 'C.UTF-8',
    FAKE_DOCKER_CONFIG: dockerConfigPath,
    FAKE_DOCKER_LOG: dockerLog,
  };
  const run = (name, args = [], { input = '', env: extra = {} } = {}) =>
    spawnSync('bash', [path.join(scripts, name), ...args], {
      cwd: root,
      env: { ...env, ...extra },
      input,
      encoding: 'utf8',
      timeout: 20000,
    });
  return { root, scripts, home, dockerConfigPath, dockerLog, run };
}

function readDockerConfig(sandbox) {
  return JSON.parse(fs.readFileSync(sandbox.dockerConfigPath, 'utf8'));
}

function readDockerLog(sandbox) {
  return fs.existsSync(sandbox.dockerLog) ? fs.readFileSync(sandbox.dockerLog, 'utf8') : '';
}

function writeKnownHosts(home, lines) {
  fs.writeFileSync(path.join(home, '.ssh', 'known_hosts'), lines.join('\n') + (lines.length ? '\n' : ''));
}

function readKnownHosts(home) {
  return fs.readFileSync(path.join(home, '.ssh', 'known_hosts'), 'utf8');
}

function writeMetadata(home, id, data) {
  fs.writeFileSync(path.join(home, '.cache', 'orca-docker-ssh', `${id}.json`), JSON.stringify(data) + '\n');
}

function readMetadata(home, id) {
  return JSON.parse(fs.readFileSync(path.join(home, '.cache', 'orca-docker-ssh', `${id}.json`), 'utf8'));
}

function lifecyclePayload(mode, resourceId) {
  return JSON.stringify({
    schemaVersion: 1,
    mode,
    recipeId: 'docker-ssh',
    instanceId: 'instance-1',
    recipeResult: { userData: { resourceId } },
  }) + '\n';
}

function resumeSandbox(t, { metadataKey = oldHostKey, knownHostKey = oldHostKey, oldPort = 41001 } = {}) {
  const sandbox = makeSandbox(t, defaultDocker({
    containers: {
      'cid-resume': { name: 'orca-docker-ssh-resume', running: false, port: '127.0.0.1:41002', hostKey: newHostKey },
    },
  }));
  writeMetadata(sandbox.home, 'cid-resume', { host: '127.0.0.1', port: oldPort, hostKey: metadataKey });
  writeKnownHosts(sandbox.home, [`[127.0.0.1]:${oldPort} ${knownHostKey}`]);
  return sandbox;
}

test('create succeeds with the static state schema', (t) => {
  const sandbox = makeSandbox(t);
  const result = sandbox.run('docker-ssh-create.sh', [], {
    env: { ORCA_VM_INSTANCE_ID: 'happy-1', ORCA_RECIPE_ID: 'docker-ssh' },
  });
  assert.equal(result.error, undefined);
  assert.equal(result.status, 0, result.stderr);
  const output = JSON.parse(result.stdout);
  assert.equal(output.schemaVersion, 1);
  assert.equal(output.connection.type, 'ssh');
  assert.match(readDockerLog(sandbox), /\["run"[^\n]*orca-claymation-auth:latest/);
});

test('resume keeps a mismatched old known_hosts entry', (t) => {
  const sandbox = resumeSandbox(t, { knownHostKey: otherHostKey });
  const result = sandbox.run('docker-ssh-resume.sh', [], { input: lifecyclePayload('resume', 'cid-resume') });
  assert.equal(result.error, undefined);
  assert.equal(result.status, 0, result.stderr);
  const knownHosts = readKnownHosts(sandbox.home);
  assert.match(knownHosts, /\[127\.0\.0\.1\]:41001 ssh-ed25519 OTHERKEY/);
  assert.match(knownHosts, /\[127\.0\.0\.1\]:41002 ssh-ed25519 NEWKEY/);
  assert.deepEqual(readMetadata(sandbox.home, 'cid-resume'), {
    host: '127.0.0.1',
    port: 41002,
    hostKey: newHostKey,
  });
});

test('resume replaces a matching old known_hosts entry', (t) => {
  const sandbox = resumeSandbox(t);
  const result = sandbox.run('docker-ssh-resume.sh', [], { input: lifecyclePayload('resume', 'cid-resume') });
  assert.equal(result.error, undefined);
  assert.equal(result.status, 0, result.stderr);
  const knownHosts = readKnownHosts(sandbox.home);
  assert.doesNotMatch(knownHosts, /41001/);
  assert.match(knownHosts, /\[127\.0\.0\.1\]:41002 ssh-ed25519 NEWKEY/);
  assert.equal(readMetadata(sandbox.home, 'cid-resume').hostKey, newHostKey);
});

test('resume failure stops the container and preserves the old known_hosts entry', (t) => {
  const sandbox = resumeSandbox(t);
  const result = sandbox.run('docker-ssh-resume.sh', [], {
    input: lifecyclePayload('resume', 'cid-resume'),
    env: { FAKE_SSH_EXIT: '1' },
  });
  assert.equal(result.error, undefined);
  assert.notEqual(result.status, 0);
  assert.equal(readDockerConfig(sandbox).containers['cid-resume'].running, false);
  const knownHosts = readKnownHosts(sandbox.home);
  assert.match(knownHosts, /\[127\.0\.0\.1\]:41001 ssh-ed25519 OLDKEY/);
  assert.doesNotMatch(knownHosts, /41002/);
});

test('destroy cleans known_hosts from metadata when the container is gone', (t) => {
  const sandbox = makeSandbox(t);
  writeMetadata(sandbox.home, 'cid-gone', { host: '127.0.0.2', port: 42001, hostKey: goneHostKey });
  writeKnownHosts(sandbox.home, ['[127.0.0.1]:42001 ssh-ed25519 OTHER', '[127.0.0.2]:42001 ' + goneHostKey]);
  const result = sandbox.run('docker-ssh-destroy.sh', [], { input: lifecyclePayload('destroy', 'cid-gone') });
  assert.equal(result.error, undefined);
  assert.equal(result.status, 0, result.stderr);
  assert.doesNotMatch(readKnownHosts(sandbox.home), /\[127\.0\.0\.2\]:42001/);
  assert.match(readKnownHosts(sandbox.home), /\[127\.0\.0\.1\]:42001 ssh-ed25519 OTHER/);
  assert.equal(fs.existsSync(path.join(sandbox.home, '.cache', 'orca-docker-ssh', 'cid-gone.json')), false);
});

test('destroy preserves a mismatched key at the metadata endpoint', (t) => {
  const sandbox = makeSandbox(t);
  writeMetadata(sandbox.home, 'cid-gone', { host: '127.0.0.2', port: 42002, hostKey: goneHostKey });
  writeKnownHosts(sandbox.home, ['[127.0.0.2]:42002 ' + otherHostKey]);
  const result = sandbox.run('docker-ssh-destroy.sh', [], { input: lifecyclePayload('destroy', 'cid-gone') });
  assert.equal(result.error, undefined);
  assert.equal(result.status, 0, result.stderr);
  assert.match(readKnownHosts(sandbox.home), /\[127\.0\.0\.2\]:42002 ssh-ed25519 OTHERKEY/);
});

test('create failure does not remove a container that won a name race', (t) => {
  const name = 'orca-docker-ssh-race-1';
  const winner = { name, running: true, port: '127.0.0.1:43000', hostKey };
  const sandbox = makeSandbox(t, defaultDocker({
    containers: { 'winner-id': winner },
    hideOnInspectOnce: [name],
  }));
  writeKnownHosts(sandbox.home, ['[127.0.0.1]:43000 ' + hostKey]);
  const result = sandbox.run('docker-ssh-create.sh', [], {
    env: { ORCA_VM_INSTANCE_ID: 'race-1', ORCA_RECIPE_ID: 'docker-ssh' },
  });
  assert.equal(result.error, undefined);
  assert.notEqual(result.status, 0);
  assert.match(readDockerLog(sandbox), new RegExp('\\["run"[^\\n]*' + name));
  assert.match(result.stderr, /Conflict|already in use|orca-docker-ssh-race-1/i);
  const containers = readDockerConfig(sandbox).containers;
  assert.ok(containers['winner-id'], 'winning container must still exist');
  assert.equal(containers['winner-id'].name, name);
  assert.match(readKnownHosts(sandbox.home), /\[127\.0\.0\.1\]:43000 ssh-ed25519 AAAAFAKEHOSTKEY/);
});

test('ensure_ssh_key regenerates an invalid private key and stale public key', (t) => {
  const sandbox = makeSandbox(t);
  const keyFile = path.join(sandbox.scripts, 'orca-docker-ssh-key');
  fs.rmSync(keyFile, { force: true });
  fs.rmSync(keyFile + '.pub', { force: true });
  fs.writeFileSync(keyFile, 'not a valid private key\n');
  fs.writeFileSync(keyFile + '.pub', 'ssh-ed25519 STALE\n');
  const result = spawnSync('bash', ['-euo', 'pipefail', '-c', 'source "$1"; ensure_ssh_key', '_', path.join(sandbox.scripts, 'common.sh')], {
    env: { HOME: sandbox.home, PATH: `${path.join(sandbox.root, 'bin')}:${process.env.PATH}` },
    encoding: 'utf8',
    timeout: 10000,
  });
  assert.equal(result.error, undefined);
  assert.equal(result.status, 0, result.stderr);
  const derive = spawnSync('ssh-keygen', ['-y', '-f', keyFile], { encoding: 'utf8' });
  assert.equal(derive.status, 0, derive.stderr);
  assert.equal(fs.readFileSync(keyFile + '.pub', 'utf8').trim(), derive.stdout.trim());
});

test('create fails closed when the auth image has no base-image label', (t) => {
  const sandbox = makeSandbox(t, defaultDocker({
    images: {
      'orca-claymation-base:latest': { id: 'sha256:base' },
      'orca-claymation-auth:latest': { id: 'sha256:auth', labels: {} },
    },
  }));
  const result = sandbox.run('docker-ssh-create.sh', [], {
    env: { ORCA_VM_INSTANCE_ID: 'unlabeled-1', ORCA_RECIPE_ID: 'docker-ssh' },
  });
  assert.equal(result.error, undefined);
  assert.notEqual(result.status, 0);
  assert.match(result.stderr, /base-image label/i);
  assert.doesNotMatch(readDockerLog(sandbox), /(^|\n)\["run"/);
});

test('create fails closed when the base image tag is missing', (t) => {
  const sandbox = makeSandbox(t, defaultDocker({
    images: {
      'orca-claymation-auth:latest': { id: 'sha256:auth', labels: { 'org.orca.base-image-id': 'sha256:base' } },
    },
  }));
  const result = sandbox.run('docker-ssh-create.sh', [], {
    env: { ORCA_VM_INSTANCE_ID: 'missing-base-1', ORCA_RECIPE_ID: 'docker-ssh' },
  });
  assert.equal(result.error, undefined);
  assert.notEqual(result.status, 0);
  assert.match(result.stderr, /base image tag not found/i);
  assert.doesNotMatch(readDockerLog(sandbox), /(^|\n)\["run"/);
});

test('state file holds static config without runtime image fields', () => {
  const state = JSON.parse(fs.readFileSync(path.join(scriptsDir, 'docker-ssh-state.json'), 'utf8'));
  for (const key of ['snapshotId', 'authSourceSnapshotId', 'baseImage', 'authImage']) {
    assert.equal(Object.hasOwn(state, key), false, `state must not contain runtime field ${key}`);
  }
  assert.equal(typeof state.baseName, 'string');
  assert.equal(state.repoUrl, 'https://github.com/fournarin/claymation.git');
  assert.equal(state.pushRemoteUrl, '');
});

test('OpenCode config keeps the LocalLLM endpoint parameterized', () => {
  const config = JSON.parse(fs.readFileSync(path.join(scriptsDir, 'opencode-config.json'), 'utf8'));
  assert.equal(config.providers.litellm.settings.baseURL, '__LOCALLLM_BASE_URL__');
});

test('base scripts leave the tracked state file byte-identical', (t) => {
  const snapshot = makeSandbox(t);
  const snapshotState = fs.readFileSync(path.join(snapshot.scripts, 'docker-ssh-state.json'));
  const snapshotResult = snapshot.run('docker-ssh-base-snapshot.sh');
  assert.equal(snapshotResult.error, undefined);
  assert.equal(snapshotResult.status, 0, snapshotResult.stderr);
  assert.deepEqual(fs.readFileSync(path.join(snapshot.scripts, 'docker-ssh-state.json')), snapshotState);

  const auth = makeSandbox(t);
  const authState = fs.readFileSync(path.join(auth.scripts, 'docker-ssh-state.json'));
  const authResult = auth.run('docker-ssh-base-auth.sh', [], {
    env: { LOCALLLM_BASE_URL: 'https://llm.example.test/v1' },
  });
  assert.equal(authResult.error, undefined);
  assert.equal(authResult.status, 0, authResult.stderr);
  assert.deepEqual(fs.readFileSync(path.join(auth.scripts, 'docker-ssh-state.json')), authState);
});

test('Dockerfile pins base image, packages, and the OpenCode installer checksum', () => {
  const dockerfile = fs.readFileSync(path.join(scriptsDir, 'Dockerfile'), 'utf8');
  assert.match(dockerfile, /^FROM node:22-bookworm-slim@sha256:[0-9a-f]{64}(?: AS \w+)?$/m);
  const aptMatch = dockerfile.match(/apt-get install -y --no-install-recommends([\s\S]*?)\s*&&\s*rm -rf/);
  assert.ok(aptMatch, 'apt install block must be present');
  const packages = aptMatch[1].replace(/\\\n/g, ' ').trim().split(/\s+/);
  assert.ok(packages.length > 0);
  for (const pkg of packages) {
    assert.match(pkg, /^[a-z0-9][a-z0-9+.-]*=[^=]+$/, `package must be pinned: ${pkg}`);
  }
  assert.match(dockerfile, /echo "[0-9a-f]{64}  \/tmp\/opencode-install\.sh" \| sha256sum -c -/);
  assert.match(dockerfile, /--version 2\.5\.1/);
});
