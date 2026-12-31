// node --test take-out.test.mjs : wt-take-out.mjs in a made-up home. A made-up user and job name: this computer's own keychain and jobs are never asked.
import { test } from 'node:test'; import assert from 'node:assert/strict'; import { spawn, spawnSync } from 'node:child_process'; import { createHash } from 'node:crypto';
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync, symlinkSync, utimesSync, writeFileSync } from 'node:fs'; import { tmpdir } from 'node:os'; import { dirname, join, relative } from 'node:path';
import { settingsWithoutUs, shellWithoutUs } from './wt-take-out.mjs';
const SCRIPT = new URL('./wt-take-out.mjs', import.meta.url).pathname, sha = (t) => createHash('sha256').update(t).digest('hex');
const put = (h, f, t) => { mkdirSync(dirname(join(h, f)), { recursive: true }); writeFileSync(join(h, f), t); };
const all = (h, d = h, o = {}) => { for (const n of readdirSync(d, { withFileTypes: true })) { const p = join(d, n.name); if (n.isDirectory()) { o[relative(h, p) + '/'] = ''; all(h, p, o); } else o[relative(h, p)] = readFileSync(p, 'utf8'); } return o; };
const go = (h, ...a) => spawnSync(process.execPath, [SCRIPT, ...a], { encoding: 'utf8', env: { HOME: h, USER: 'wt-nobody-test', PATH: '/usr/bin:/bin', WT_SEAT_TEST_ENDPOINTS: '1' } });
const home = (own) => { const h = mkdtempSync(join(tmpdir(), 'wt-out-')); mkdirSync(join(h, '.local/share'), { recursive: true }); mkdirSync(join(h, '.local/bin')); symlinkSync(join(h, 'work/letter.txt'), join(h, '.local/bin/own')); mkdirSync(join(h, 'Library')); put(h, 'work/letter.txt', 'mine'); put(h, '.claude/projects/p/chat.jsonl', 'a chat'); put(h, '.claude/state/mcp-discover-verdicts.json', '{}'); put(h, '.claude/state/device-mcp-consent.json', '{}'); put(h, '.claude.json', '{}'); for (const [f, t] of Object.entries(own ?? {})) put(h, f, t); return h; };
const HOOK = (h, f) => ({ type: 'command', command: `"/usr/local/bin/node" ${h}/.claude/hooks/${f}` });
/** What the set-up puts in, as the real one does it. */
function rules(h, { hashes = true, half = false } = {}) {
	const files = { 'hooks/guard.mjs': 'guard', 'hooks/lib/x.mjs': 'x', 'skills/wt-lanes/SKILL.md': 'lanes', 'bin/count': 'c' };
	for (const [f, t] of Object.entries(files)) put(h, `.claude/${f}`, t);
	put(h, '.claude/hooks/.cacp-user', 'ada'); put(h, '.claude/bootstrap/wt-golden-bootstrap.mjs', 'boot'); put(h, '.claude/.device-id', 'd1'); put(h, '.claude/wikitata_env.sh', 'export WT_USER=ada'); put(h, '.wt-connect-backups/20261230-230345/z', 'z'); put(h, 'wt-connect-20261230-230345.log', 'log');
	const zsh = join(h, '.zshrc'), e = `${h}/.claude/wikitata_env.sh`; writeFileSync(zsh, `${existsSync(zsh) ? readFileSync(zsh, 'utf8') : ''}\n[ -f "${e}" ] && source "${e}"\n`);
	mkdirSync(join(h, '.local/bin'), { recursive: true }); symlinkSync(join(h, '.claude/bin/count'), join(h, '.local/bin/count'));
	if (half) return;
	const sp = join(h, '.claude/settings.json'), s = existsSync(sp) ? JSON.parse(readFileSync(sp, 'utf8')) : {};
	s.hooks ??= {}; (s.hooks.Stop ??= []).push({ hooks: [HOOK(h, 'guard.mjs')] }); (s.hooks.SessionStart ??= []).push({ hooks: [{ type: 'command', command: `node ${h}/.claude/bootstrap/wt-golden-bootstrap.mjs --session-start` }] });
	s.env = { ...s.env, WT_ONE: '1' }; s._wtCoreEnvKeys = ['WT_ONE']; s.permissions = { ...s.permissions, allow: [...(s.permissions?.allow ?? []), 'Bash(ls:*)'] }; s._wtCorePermissions = { allow: ['Bash(ls:*)'] };
	writeFileSync(sp, JSON.stringify(s, null, 2)); put(h, '.claude/CLAUDE.md', 'wikiTaTa rules');
	const git = (...a) => spawnSync('git', ['config', '--global', ...a], { env: { HOME: h, PATH: '/usr/bin:/bin' }, encoding: 'utf8' }), prev = git('--get', 'commit.gpgsign').stdout.trim() || null; git('gpg.format', 'ssh'); git('commit.gpgsign', 'true');
	put(h, 'Library/LaunchAgents/com.wikitata.wttest-nobody.plist', `<string>${h}/.claude/bin/count</string>`); put(h, '.wikitata/journal/state.json', '{"writes_waiting":0}'); put(h, '.claude/state/seen', '1');
	put(h, '.claude/state/golden-installed.json', JSON.stringify({ files: Object.keys(files), ...(hashes ? { file_sha256: Object.fromEntries(Object.entries(files).map(([f, t]) => [f, sha(t)])) } : {}), applied_at: new Date().toISOString(), claude_md: { sha256: sha('wikiTaTa rules') }, managed_git_config: { 'gpg.format': { value: 'ssh', previous: null }, 'commit.gpgsign': { value: 'true', previous: prev } } }));
}
const OWN = (h) => ({ '.claude/settings.json': '{ "model": "opus",\n  "hooks": { "Stop": [ { "hooks": [ { "type": "command", "command": "say done" } ] } ] }, "permissions": { "allow": ["Bash(git status)"] }, "env": { "MY": "1" } }\n', '.claude/CLAUDE.md': 'my own rules\n', '.claude/hooks/guard.mjs': 'my own guard', '.claude/hooks/mine.sh': 'mine', '.claude/skills/mine/SKILL.md': 'mine', '.gitconfig': '[user]\n\tname = Ada\n[commit]\n\tgpgsign = false\n', '.zshrc': 'alias ll="ls -l"\n', '.wikitata/notes.txt': 'was here' });

for (const [name, own, o] of [['a clean computer', null, {}], ['a computer with its own settings, hooks and rules', OWN, {}], ['the same, no hashes in the record', OWN, { hashes: false }], ['a set-up that stopped half way', OWN, { half: true }], ['half way on a clean computer', null, { half: true }]])
	test(`${name}: afterwards everything is as it was before`, () => {
		const h = home(own?.()), was = all(h); assert.equal(go(h, 'before').status, 0); rules(h, o);
		const dry = all(h), d = go(h, 'out', '--dry'); assert.equal(d.status, 0, d.stderr); assert.deepEqual(all(h), dry, '--dry changes nothing');
		const r = go(h, 'out'); assert.equal(r.status, 0, r.stdout + r.stderr); const now = all(h); if (o.half) { const c = /^wt:copies=(.*)\n$/.exec(r.stdout)[1]; assert.equal(readFileSync(join(c, 'hooks/guard.mjs'), 'utf8'), 'guard'); for (const k of Object.keys(now)) if (k.startsWith('.local/share/wikitata/')) delete now[k]; } else assert.equal(r.stdout, ''); delete now['.local/share/wikitata/'];
		assert.deepEqual(now, was); assert.equal(go(h, 'out').status, 0, 'a second time does no harm'); rmSync(h, { recursive: true });
	});
test('what the person changed since stays', () => {
	const h = home(OWN()); go(h, 'before'); rules(h); put(h, '.claude/hooks/lib/x.mjs', 'x, better'); put(h, '.claude/CLAUDE.md', 'wikiTaTa rules and mine'); put(h, '.claude/hooks/new.sh', 'new');
	const sp = join(h, '.claude/settings.json'), s = JSON.parse(readFileSync(sp, 'utf8')); s.model = 'sonnet'; s.hooks.Stop.push({ hooks: [{ type: 'command', command: 'say later' }] }); writeFileSync(sp, JSON.stringify(s)); writeFileSync(join(h, '.zshrc'), readFileSync(join(h, '.zshrc'), 'utf8') + 'alias g=git\n');
	spawnSync('git', ['config', '--global', 'commit.gpgsign', 'maybe'], { env: { HOME: h, PATH: '/usr/bin:/bin' } });
	const r = go(h, 'out'); assert.equal(r.status, 0, r.stdout + r.stderr); const n = all(h);
	assert.equal(n['.claude/hooks/lib/x.mjs'], 'x, better'); assert.equal(n['.claude/CLAUDE.with-your-changes.md'], 'wikiTaTa rules and mine'); assert.equal(n['.claude/CLAUDE.md'], 'my own rules\n'); assert.equal(n['.claude/hooks/new.sh'], 'new'); assert.equal(n['.zshrc'], 'alias ll="ls -l"\nalias g=git\n'); assert.match(n['.gitconfig'], /gpgsign = maybe/);
	const t = JSON.parse(n['.claude/settings.json']); assert.deepEqual(t, { model: 'sonnet', hooks: { Stop: [{ hooks: [{ type: 'command', command: 'say done' }] }, { hooks: [{ type: 'command', command: 'say later' }] }] }, permissions: { allow: ['Bash(git status)'] }, env: { MY: '1' } });
	assert.match(r.stdout, /wt:kept=.*x\.mjs/); assert.match(r.stdout, /wt:kept=.*with-your-changes/);
});
test('a check of ours that is just ending is waited for, one that does not end is ended, and a program of the person goes on', async () => {
	const h = home(OWN()); go(h, 'before'); rules(h);
	const loop = (f, js) => { put(h, `.claude/${f}`, js); return spawn(process.execPath, [join(h, '.claude', f)], { stdio: 'ignore' }); };
	const late = `import { mkdirSync, writeFileSync } from 'node:fs'; setTimeout(() => { mkdirSync('${h}/.wikitata/journal', { recursive: true }); writeFileSync('${h}/.wikitata/journal/state.json', '{}'); }, 1500);`;
	const a = loop('hooks/lib/x.mjs', late), b = loop('hooks/guard.mjs', "process.on('SIGTERM', () => {}); setInterval(() => {}, 1000)"), c = loop('hooks/mine.mjs', 'setInterval(() => {}, 1000)');
	await new Promise((r) => setTimeout(r, 400)); const r = go(h, 'out'); assert.equal(r.status, 0, r.stdout + r.stderr); await new Promise((x) => setTimeout(x, 300));
	assert.ok(!existsSync(join(h, '.wikitata/journal')), 'nothing written afterwards'); assert.equal(a.exitCode, 0); assert.equal(b.signalCode, 'SIGKILL'); assert.equal(c.exitCode ?? c.signalCode, null); c.kill();
});
test('work that still waits to be saved: nothing is taken out', () => {
	const h = home(); go(h, 'before'); rules(h); put(h, '.claude/hooks/lib/journal.mjs', ''); put(h, '.wikitata/journal/state.json', '{"writes_waiting":3}'); const was = all(h), r = go(h, 'out');
	assert.equal(r.status, 1); assert.match(r.stdout, /wt:why=offline\nwt:detail=3 pieces/); assert.deepEqual(all(h), was);
});
test('settings.json that cannot be read: no file of ours goes, so no hook is left without its file', () => {
	const h = home(); go(h, 'before'); rules(h); writeFileSync(join(h, '.claude/settings.json'), '{ broken'); const r = go(h, 'out'); assert.equal(r.status, 1); assert.ok(existsSync(join(h, '.claude/hooks/guard.mjs')));
});
test('an older computer without the list: only what the record names goes, each with a copy', () => {
	const h = home(OWN()); rules(h); put(h, '.claude/state/other', 'x'); const r = go(h, 'out'); assert.equal(r.status, 0, r.stdout + r.stderr); const n = all(h), copies = /wt:copies=(.*)/.exec(r.stdout)[1];
	assert.ok(!n['.claude/hooks/guard.mjs']); assert.equal(readFileSync(join(copies, 'hooks/guard.mjs'), 'utf8'), 'guard'); assert.equal(n['.claude/hooks/mine.sh'], 'mine'); assert.equal(n['.claude/projects/p/chat.jsonl'], 'a chat'); assert.equal(JSON.parse(n['.claude/settings.json']).model, 'opus');
});
test('rules that were here before the list: the list says so, and they count as an older computer', () => { const h = home(); rules(h); const r = go(h, 'before'); assert.match(r.stderr, /here already/); assert.equal(JSON.parse(readFileSync(join(h, '.local/share/wikitata/before/list.json'), 'utf8')).had, true); });
test('the list is written once and only the person can read it', () => { const h = home(OWN()); go(h, 'before'); const f = join(h, '.local/share/wikitata/before/list.json'), a = readFileSync(f, 'utf8'); rules(h); go(h, 'before'); assert.equal(readFileSync(f, 'utf8'), a); assert.equal(statSync(f).mode & 0o077, 0); assert.equal(statSync(dirname(f)).mode & 0o077, 0); });
test('pure parts', () => { assert.deepEqual(settingsWithoutUs({ env: { WT_GUARD_ENFORCE: '1', MY: '2' } }, () => false), { env: { MY: '2' } }); assert.deepEqual(settingsWithoutUs({ hooks: { Stop: [{ matcher: 'x', hooks: [] }] }, a: 1 }, () => true), { hooks: { Stop: [{ matcher: 'x', hooks: [] }] }, a: 1 }); assert.equal(shellWithoutUs('a\n\n[ -f "/h/.claude/wikitata_env.sh" ] && source "/h/.claude/wikitata_env.sh"\n'), 'a\n'); });
