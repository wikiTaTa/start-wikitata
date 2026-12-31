// node --test take-out.test.mjs : wt-take-out.mjs in a made-up home. A made-up user and job name: this computer's own keychain and jobs are never asked.
import { test } from 'node:test'; import assert from 'node:assert/strict'; import { spawn, spawnSync } from 'node:child_process'; import { createHash } from 'node:crypto';
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync, symlinkSync, utimesSync, writeFileSync } from 'node:fs'; import { tmpdir } from 'node:os'; import { dirname, join, relative } from 'node:path';
import { settingsWithoutUs, shellWithoutUs, sshWithoutUs } from './wt-take-out.mjs';
const SCRIPT = new URL('./wt-take-out.mjs', import.meta.url).pathname, sha = (t) => createHash('sha256').update(t).digest('hex');
const put = (h, f, t) => { mkdirSync(dirname(join(h, f)), { recursive: true }); writeFileSync(join(h, f), t); };
const all = (h, d = h, o = {}) => { for (const n of readdirSync(d, { withFileTypes: true })) { const p = join(d, n.name); if (n.isDirectory()) { o[relative(h, p) + '/'] = ''; all(h, p, o); } else o[relative(h, p)] = readFileSync(p, 'utf8'); } return o; };
const go = (h, ...a) => spawnSync(process.execPath, [SCRIPT, ...a], { encoding: 'utf8', env: { HOME: h, USER: 'wt-nobody-test', PATH: '/usr/bin:/bin', WT_SEAT_TEST_ENDPOINTS: '1' } });
const home = (own) => { const h = mkdtempSync(join(tmpdir(), 'wt-out-')); mkdirSync(join(h, '.local/share'), { recursive: true }); mkdirSync(join(h, '.local/bin')); symlinkSync(join(h, 'work/letter.txt'), join(h, '.local/bin/own')); mkdirSync(join(h, 'Library')); put(h, 'work/letter.txt', 'mine'); put(h, '.claude/projects/p/chat.jsonl', 'a chat'); put(h, '.claude/state/mcp-discover-verdicts.json', '{}'); put(h, '.claude/state/device-mcp-consent.json', '{}'); put(h, '.claude.json', '{}'); for (const [f, t] of Object.entries(own ?? {})) put(h, f, t); return h; };
const HOOK = (h, f) => ({ type: 'command', command: `"/usr/local/bin/node" ${h}/.claude/hooks/${f}` });
/** What the set-up puts in, as the real one does it. */
function rules(h, { hashes = true, half = false } = {}) {
	const files = { 'hooks/guard.mjs': 'guard', 'hooks/lib/x.mjs': "mkdir('.claude/state/seen'); touch('.claude/state/seen-' + id); touch('.claude/state/turn-seen-' + id)", 'skills/wt-lanes/SKILL.md': 'lanes', 'bin/count': 'c' };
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
	put(h, 'Library/LaunchAgents/com.wikitata.wttest-nobody.plist', `<string>${h}/.claude/bin/count</string>`); put(h, '.wikitata/journal/state.json', '{"writes_waiting":0}'); put(h, '.claude/state/seen', '1'); put(h, '.claude/code-index/.fuse/a-1', '1'); put(h, '.claude/.wt-sb-url', 'x'); put(h, '.claude/state/seen.tmp', '1'); put(h, '.claude/state/turn-seen-verify-myb4ihl0', '1'); put(h, '.claude/state/turn-seen-verify.json', '1'); put(h, '.claude/state/seen-12345678-1234-1234-1234-123456789abc', '1');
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
/** The journal's own counting, as hooks/lib/journal.mjs does it; `replay` sends nothing here. */
const JOURNAL = (exit = 0) => `import { readdirSync, readFileSync } from 'node:fs'; import { join } from 'node:path';
export function scanJournal(dir) { const r = { waiting: [], acked: new Set(), dead: new Set(), held: new Set() }; let n = []; try { n = readdirSync(dir).filter((x) => x.endsWith('.jsonl')); } catch { return r; }
	for (const f of n) { const puts = new Map(), shut = new Set(); for (const l of readFileSync(join(dir, f), 'utf8').split('\\n')) { let o; try { o = JSON.parse(l); } catch { continue; } if (o.t === 'put') puts.set(o.client_uuid, o); else { shut.add(o.client_uuid); r[{ ack: 'acked', dead: 'dead', held: 'held' }[o.t]].add(o.client_uuid); } } r.waiting.push(...[...puts.values()].filter((p) => !shut.has(p.client_uuid))); } return r; }
if (process.argv[2] === 'replay') process.exit(${exit});`;
const line = (t, id) => `${JSON.stringify({ t, client_uuid: id, payload: 'my words' })}\n`;
for (const [name, files, exit] of [['a write that was never answered, and the state file says 0', { 'a.jsonl': line('put', 1), 'state.json': '{"writes_waiting":0}' }], ['the state file is gone', { 'a.jsonl': line('put', 1) }], ['the state file cannot be read', { 'a.jsonl': line('put', 1), 'state.json': '{ bro' }], ['a write left in the settled folder', { 'settled/a.jsonl': line('put', 1), 'b.jsonl': '' }], ['the state file counts more than the journal', { 'a.jsonl': line('put', 1) + line('ack', 1), 'state.json': '{"writes_waiting":3}' }]])
	test(`work that still waits (${name}): it stops before the first change`, () => {
		const h = home(OWN()); go(h, 'before'); rules(h); put(h, '.claude/hooks/lib/journal.mjs', JOURNAL(exit)); rmSync(join(h, '.wikitata/journal'), { recursive: true }); for (const [f, t] of Object.entries(files)) put(h, `.wikitata/journal/${f}`, t);
		const was = all(h), r = go(h, 'out'); assert.equal(r.status, 1); assert.match(r.stdout, /wt:why=offline\nwt:detail=\d pieces/); assert.deepEqual(all(h), was);
	});
for (const [name, text, exit, lib] of [['a refused write', line('put', 1) + line('dead', 1), 0, true], ['a write held for the person', line('put', 1) + line('held', 1), 0, true], ['a replay that ended with an error', line('put', 1) + line('ack', 1), 1, true], ['a line cut off by a crash', line('put', 1) + line('ack', 1) + '{"t":"pu', 0, true], ['no journal program any more', line('put', 1), 0, false]])
	test(`words that wikiTaTa never got (${name}): they are kept, and the place is named`, () => {
		const h = home(); go(h, 'before'); rules(h); if (lib) put(h, '.claude/hooks/lib/journal.mjs', JOURNAL(exit)); put(h, '.wikitata/journal/a.jsonl', text);
		const r = go(h, 'out'); assert.equal(r.status, 0, r.stdout + r.stderr); const to = /wt:unsent=(.*)/.exec(r.stdout)[1]; assert.equal(readFileSync(join(to, 'a.jsonl'), 'utf8'), text); assert.ok(!existsSync(join(h, '.wikitata')));
	});
test('everything was sent: no copy is left behind', () => { const h = home(); go(h, 'before'); rules(h); put(h, '.claude/hooks/lib/journal.mjs', JOURNAL()); put(h, '.wikitata/journal/a.jsonl', line('put', 1) + line('ack', 1)); const r = go(h, 'out'); assert.equal(r.stdout.match(/wt:unsent/), null); assert.ok(!existsSync(join(h, '.local/share/wikitata/taken-out/')) || !readdirSync(join(h, '.local/share/wikitata/taken-out')).length || !/not-sent/.test(Object.keys(all(h)).join())); });
for (const [name, why, breakIt] of [
	['settings.json cannot be read', 'unknown', (h) => put(h, '.claude/settings.json', '{ broken')],
	['the record cannot be read', 'unknown', (h) => put(h, '.claude/state/golden-installed.json', '{ broken')],
	['the list cannot be read', 'unknown', (h) => put(h, '.local/share/wikitata/before/list.json', '{ broken')],
	['an earlier copy is not whole', 'unknown', (h) => put(h, '.local/share/wikitata/before/claude/CLAUDE.md', 'half')],
	['a folder cannot be written', 'permission', (h) => chmodSync(join(h, '.claude/skills/wt-lanes'), 0o500)],
	['the shell file cannot be written', 'permission', (h) => chmodSync(join(h, '.zshrc'), 0o400)],
]) test(`it cannot go through to the end (${name}): it stops before the first change, and the server hears nothing`, () => {
	const h = home(OWN()); go(h, 'before'); rules(h); put(h, '.claude/hooks/lib/seat-rpc.mjs', `import { writeFileSync } from 'node:fs'; export const seatRpc = async () => writeFileSync('${h}/told', '');`); breakIt(h);
	const was = all(h), r = go(h, 'out'); assert.equal(r.status, 1, r.stdout); assert.match(r.stdout, new RegExp(`wt:why=${why}\\nwt:detail=.*nothing was changed`)); assert.deepEqual(all(h), was); chmodSync(join(h, '.claude/skills/wt-lanes'), 0o700);
});
test('a file of ours that nobody changes and nobody may write does not hold it up', () => { const h = home({ '.ssh/config': 'Host a\n' }); chmodSync(join(h, '.ssh/config'), 0o400); go(h, 'before'); rules(h); assert.equal(go(h, 'out').status, 0); });
test('the server hears it once, when the parts are out and the sign-in and the record are still there; what the call writes goes too', () => {
	const h = home(OWN()), was = all(h); go(h, 'before'); rules(h);
	put(h, '.claude/hooks/lib/seat-rpc.mjs', `import { appendFileSync, existsSync, mkdirSync, writeFileSync } from 'node:fs'; const C = '${h}/.claude/'; export const seatRpc = async (fn, a) => { appendFileSync('${h}/told', JSON.stringify([fn, a.p_device, existsSync(C + 'hooks/lib/x.mjs'), existsSync(C + 'state/golden-installed.json')]) + '\\n'); mkdirSync(C + 'state', { recursive: true }); writeFileSync(C + 'state/seen-by-call', ''); };`);
	const g = JSON.parse(readFileSync(join(h, '.claude/state/golden-installed.json'), 'utf8')); g.files.push('hooks/lib/seat-rpc.mjs'); put(h, '.claude/state/golden-installed.json', JSON.stringify(g));
	const r = go(h, 'out'); assert.equal(r.status, 0, r.stdout + r.stderr); assert.equal(readFileSync(join(h, 'told'), 'utf8'), '["wt_setup_parts_taken_out","d1",false,true]\n'); const now = all(h); delete now.told; delete now['.local/share/wikitata/']; assert.deepEqual(now, was);
});
test('what our code does not name in ~/.claude/state and in the hooks folder stays, with and without a list', () => {
	for (const list of [true, false]) { const h = home(); if (list) go(h, 'before'); rules(h); for (const f of ['my-notes.txt', 'seen-films.txt', 'turn-lists.txt']) put(h, `.claude/state/${f}`, 'mine'); put(h, '.claude/live-facts.json', 'mine'); put(h, '.claude/hooks/mine.log', 'mine'); put(h, '.claude/bootstrap/mine.txt', 'mine'); const r = go(h, 'out'); assert.equal(r.status, 0, r.stdout + r.stderr); const n = all(h); for (const f of ['live-facts.json', 'state/my-notes.txt', 'state/seen-films.txt', 'state/turn-lists.txt', 'hooks/mine.log', 'bootstrap/mine.txt']) assert.equal(n[`.claude/${f}`], 'mine', `${f} ${list}`); assert.ok(!('.claude/state/seen' in n)); }
});
test('an older computer without the list: only what the record names goes, each with a copy', () => {
	const h = home(OWN()); rules(h); put(h, '.claude/state/other', 'x'); const r = go(h, 'out'); assert.equal(r.status, 0, r.stdout + r.stderr); const n = all(h), copies = /wt:copies=(.*)/.exec(r.stdout)[1];
	assert.ok(!n['.claude/hooks/guard.mjs']); assert.equal(readFileSync(join(copies, 'hooks/guard.mjs'), 'utf8'), 'guard'); assert.equal(n['.claude/hooks/mine.sh'], 'mine'); assert.equal(n['.claude/projects/p/chat.jsonl'], 'a chat'); assert.equal(JSON.parse(n['.claude/settings.json']).model, 'opus');
});
test('rules that were here before the list: the list says so, and they count as an older computer', () => { const h = home(); rules(h); const r = go(h, 'before'); assert.match(r.stderr, /here already/); assert.equal(JSON.parse(readFileSync(join(h, '.local/share/wikitata/before/list.json'), 'utf8')).had, true); });
test('the list is written once and only the person can read it', () => { const h = home(OWN()); go(h, 'before'); const f = join(h, '.local/share/wikitata/before/list.json'), a = readFileSync(f, 'utf8'); rules(h); go(h, 'before'); assert.equal(readFileSync(f, 'utf8'), a); assert.equal(statSync(f).mode & 0o077, 0); assert.equal(statSync(dirname(f)).mode & 0o077, 0); });
test('git folders that fetch through one of our files get their earlier address back, others are left alone', () => {
	const h = home(), git = (d, ...a) => spawnSync('git', ['config', '--file', join(h, 'git', d, '.git/config'), ...a], { env: { HOME: h, PATH: '/usr/bin:/bin' }, encoding: 'utf8' }).stdout.trim();
	for (const [d, u] of [['ours', 'git@github-read:acme/app.git'], ['moved', 'git@github-read:acme/app.git'], ['other', 'git@example.com:me/x.git']]) { mkdirSync(join(h, 'git', d, '.git'), { recursive: true }); git(d, 'remote.origin.url', u); }
	const was = readFileSync(join(h, 'git/ours/.git/config'), 'utf8'), other = readFileSync(join(h, 'git/other/.git/config'), 'utf8'); go(h, 'before'); rules(h);
	for (const d of ['ours', 'moved']) for (const [k, v] of [['wt.previousOriginUrl', 'git@github-read:acme/app.git'], ['core.sshCommand', `"${h}/.claude/hooks/lib/wt-git-ssh" github-read`], ['ssh.variant', 'ssh'], ['remote.origin.url', 'git@github.com:acme/app.git']]) git(d, k, v);
	git('moved', 'remote.origin.url', 'git@github.com:me/fork.git'); assert.equal(go(h, 'out').status, 0);
	assert.equal(git('ours', '--get', 'remote.origin.url'), 'git@github-read:acme/app.git'); assert.equal(git('ours', '--get', 'core.sshCommand'), ''); assert.equal(readFileSync(join(h, 'git/ours/.git/config'), 'utf8').replace(/^\[core\]\n/m, ''), was);
	assert.equal(git('moved', '--get', 'remote.origin.url'), 'git@github.com:me/fork.git'); assert.equal(git('moved', '--get', 'core.sshCommand'), ''); assert.equal(readFileSync(join(h, 'git/other/.git/config'), 'utf8'), other);
});
test('a shell file and an ssh file that are only there because of the rules go; what the person has in them stays', () => {
	const line = '\n# wikiTaTa golden: user commands (x) on PATH\nexport PATH="$HOME/.local/bin:$PATH"\n', block = '# >>> wikiTaTa golden: seat ssh hosts >>>\nInclude /x\n# <<< wikiTaTa golden <<<\n\n';
	const a = home(); go(a, 'before'); rules(a); writeFileSync(join(a, '.zprofile'), line); put(a, '.ssh/config', block); assert.equal(go(a, 'out').status, 0); assert.ok(!existsSync(join(a, '.zprofile')) && !existsSync(join(a, '.ssh/config')));
	const b = home({ '.zprofile': 'mine\n', '.ssh/config': 'Host me\n  User ada\n' }); go(b, 'before'); rules(b); writeFileSync(join(b, '.zprofile'), 'mine\n' + line); writeFileSync(join(b, '.ssh/config'), block + 'Host me\n  User ada\n'); assert.equal(go(b, 'out').status, 0);
	assert.equal(readFileSync(join(b, '.zprofile'), 'utf8'), 'mine\n'); assert.equal(readFileSync(join(b, '.ssh/config'), 'utf8'), 'Host me\n  User ada\n'); assert.equal(sshWithoutUs('Host x\n'), 'Host x\n');
});
test('a folder with one of our names that stood here before the first set-up stays, with everything in it, also an empty one', () => {
	const h = home({ '.claude/code-index/mine.txt': 'mine' }); mkdirSync(join(h, '.claude/wt-cloud')); go(h, 'before'); rules(h); put(h, '.claude/code-index/later.txt', 'mine, later'); put(h, '.claude/wt-cloud/later.txt', 'mine, later');
	const r = go(h, 'out'); assert.equal(r.status, 0, r.stdout + r.stderr); const n = all(h); assert.equal(n['.claude/code-index/mine.txt'], 'mine'); assert.equal(n['.claude/code-index/later.txt'], 'mine, later'); assert.equal(n['.claude/wt-cloud/later.txt'], 'mine, later');
	const o = home(); rules(o); put(o, '.claude/code-index/x', 'whose?'); const q = go(o, 'out'); assert.equal(readFileSync(join(/wt:copies=(.*)/.exec(q.stdout)[1], 'code-index/x'), 'utf8'), 'whose?'); assert.ok(!existsSync(join(o, '.claude/code-index')));
});
test('both installers ask Claude for the hello in the same words', () => { const said = (f) => /claude -p '([^']+)'/.exec(readFileSync(new URL(f, import.meta.url), 'utf8'))[1]; assert.equal(said('./setup.sh'), said('./onboard-windows.ps1')); assert.match(said('./setup.sh'), /ask me nothing/); });
test('pure parts', () => { assert.deepEqual(settingsWithoutUs({ env: { WT_GUARD_ENFORCE: '1', MY: '2' } }, () => false), { env: { MY: '2' } }); assert.deepEqual(settingsWithoutUs({ hooks: { Stop: [{ matcher: 'x', hooks: [] }] }, a: 1 }, () => true), { hooks: { Stop: [{ matcher: 'x', hooks: [] }] }, a: 1 }); assert.equal(shellWithoutUs('a\n\n[ -f "/h/.claude/wikitata_env.sh" ] && source "/h/.claude/wikitata_env.sh"\n'), 'a\n'); });
