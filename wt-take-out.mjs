#!/usr/bin/env node
// Takes wikiTaTa's rules and checks off this computer again. One file for Mac, Windows and Linux; setup.sh and onboard-windows.ps1 call it.
//   node wt-take-out.mjs before        right before the rules go in, once: what is here now, with a copy of the person's own files
//   node wt-take-out.mjs out [--dry]   takes out what wikiTaTa put here; --dry only says what it would do
// The law: what was here before comes back as it was, what the person changed since stays, and nothing that is not ours is touched:
// no chat, no project, no sign-in of Claude, no connector of the Claude account. It can run again after it stopped half way.
// Answers are `wt:key=value` lines: wt:kept=<path> for a file that stays because the person changed it; wt:why= and exit 1 when nothing was
// taken out. It never prints a secret, and never puts one into a command line.
import { createHash } from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { copyFileSync, existsSync, lstatSync, mkdirSync, readFileSync, readdirSync, readlinkSync, realpathSync, renameSync, rmSync, rmdirSync, statSync, unlinkSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { dirname, join, relative } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const WIN = process.platform === 'win32', MAC = process.platform === 'darwin', H = homedir(), C = join(H, '.claude');
export const HOME_DIR = WIN ? join(process.env.LOCALAPPDATA || join(H, 'AppData/Local'), 'wikitata') : join(H, '.local/share/wikitata');
const B = join(HOME_DIR, 'before'), LIST = join(B, 'list.json');
const KEYCHAIN = ['WT_CACP_TOKEN', 'wt-selfheal-token', 'WT_SEAT_SIGNING_KEY'];
const APPDATA = join(process.env.APPDATA || join(H, 'AppData/Roaming'), 'wikitata'), PROGRAMDATA = join(process.env.PROGRAMDATA || 'C:/ProgramData', 'wikitata');
const WIN_FILES = [join(APPDATA, 'wt-cacp.dpapi'), join(APPDATA, 'WT_SEAT_SIGNING_KEY.dpapi'), join(PROGRAMDATA, 'selfheal-token.dpapi'), join(PROGRAMDATA, 'selfheal.json')];
const WIN_JOBS = ['wikitata-selfheal'];
/** The key the rules use for "push over the address that may write" (PUSH_REWRITE_KEY in wt-golden-bootstrap.mjs). */
const PUSH_KEY = 'url.git@github.com:.pushInsteadOf';
/** Files outside ~/.claude that wikiTaTa writes a part into. */
const SHARED = ['.gitconfig', '.zshrc', '.zprofile', '.bashrc', '.profile', '.ssh/config'];
/** In ~/.claude, and never ours: the person's chats and what Claude itself keeps. */
const CLAUDES = /^(projects|file-history|plugins|cache|backups|downloads|debug|image-spool|plans|sessions|session-env|shell-snapshots|statsig|todos|telemetry|skills\/synced|state\/(mcp-discover-verdicts|device-[a-z-]+)\.json|history\.jsonl|\.credentials\.json|\.last-cleanup)(\/|$)/;
const BIG = 2 << 20;
/** The folders of ~/.claude the rules write into. */
const RULES_DIRS = /^(hooks|skills|bin|wt-guard|selfheal|drive|cloud|claude-md|settings|password-window-guard|ssh|commands|agents)\//;
/** What the set-up and its checks write beside ~/.claude. */
const OURS_HOME = /^(\.wikitata|\.wt-connect-backups|wt-connect-\d{8}-\d{6}\.log)$/;

const read = (p) => { try { return readFileSync(p); } catch { return null; } };
const json = (p) => { try { return JSON.parse(readFileSync(p, 'utf8')); } catch { return null; } };
const sha = (b) => createHash('sha256').update(b).digest('hex');
const run = (cmd, args, o = {}) => spawnSync(cmd, args, { encoding: 'utf8', timeout: 20_000, stdio: ['ignore', 'pipe', 'pipe'], windowsHide: true, ...o });
const say = (k, v) => process.stdout.write(`wt:${k}=${v}\n`);
const slash = (p) => p.replace(/\\/g, '/');
function walk(root, skip = () => false, at = root, out = []) {
	let names = []; try { names = readdirSync(at); } catch { return out; }
	for (const n of names) { const p = join(at, n), r = slash(relative(root, p)); if (skip(r)) continue; let s; try { s = lstatSync(p); } catch { continue; } if (s.isDirectory()) walk(root, skip, p, out); else out.push(r); }
	return out;
}
const names = (d) => { try { return readdirSync(d); } catch { return []; } };
const inKeychain = (s) => MAC && run('/usr/bin/security', ['find-generic-password', '-a', process.env.USER || '', '-s', s]).status === 0;
const ownMcp = () => !!json(join(H, '.claude.json'))?.mcpServers?.wikitata;
const jobsDir = join(H, 'Library/LaunchAgents');

// ── before ────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
export function before() {
	if (existsSync(LIST)) return 'there already';
	// rules that are here already came another way: there is no "before" to go back to, and the list says so
	const had = existsSync(join(C, 'state/golden-installed.json'));
	const list = { v: 1, at: new Date().toISOString(), had, claude: existsSync(C), files: {}, shared: {}, home: names(H).filter((n) => OURS_HOME.test(n)).flatMap((n) => (lstatSync(join(H, n)).isDirectory() ? walk(join(H, n)).map((r) => `${n}/${r}`) : [n])),
		jobs: names(jobsDir), jobsDir: existsSync(jobsDir), keychain: KEYCHAIN.filter(inKeychain), win: WIN ? WIN_FILES.filter(existsSync) : [], mcp: ownMcp() };
	mkdirSync(B, { recursive: true, mode: 0o700 });
	const keep = (from, name) => { const b = read(from); if (!b) return null; if (b.length <= BIG) { const to = join(B, name); mkdirSync(dirname(to), { recursive: true, mode: 0o700 }); copyFileSync(from, to); } return sha(b); };
	for (const r of walk(C, (p) => CLAUDES.test(p))) list.files[r] = keep(join(C, r), `claude/${r}`);
	for (const f of SHARED) if (existsSync(join(H, f))) list.shared[f] = keep(join(H, f), `home/${f}`);
	const tmp = `${LIST}.new`; writeFileSync(tmp, JSON.stringify(list), { mode: 0o600 }); renameSync(tmp, LIST); // the list last: without it there was no "before"
	return had ? 'rules were here already' : 'written';
}

// ── settings.json: our part only ──────────────────────────────────────────────────────────────────────────────────────────────────
/** `ours(command)` says whether a hook runs one of our files. `was` = the settings from before, for a value we had written over. */
export function settingsWithoutUs(cfg, ours, was = {}) {
	const s = structuredClone(cfg);
	for (const [event, groups] of Object.entries(s.hooks ?? {})) {
		if (!Array.isArray(groups)) continue;
		const left = groups.map((g) => (Array.isArray(g?.hooks) ? { ...g, hooks: g.hooks.filter((h) => !ours(String(h?.command ?? ''))) } : g)).filter((g, i) => !Array.isArray(g?.hooks) || g.hooks.length || !groups[i].hooks.length);
		if (left.length) s.hooks[event] = left; else delete s.hooks[event];
	}
	if (s.hooks && !Object.keys(s.hooks).length && !was.hooks) delete s.hooks;
	for (const k of new Set([...(Array.isArray(s._wtCoreEnvKeys) ? s._wtCoreEnvKeys : []), 'WT_GUARD_ENFORCE'])) if (s.env) { if (was.env && k in was.env) s.env[k] = was.env[k]; else delete s.env[k]; }
	if (s.env && !Object.keys(s.env).length && !was.env) delete s.env;
	const p = s._wtCorePermissions;
	if (p && typeof p === 'object') {
		const allow = p.allow ?? p['permissions.allow'];
		if (Array.isArray(allow) && Array.isArray(s.permissions?.allow)) s.permissions.allow = s.permissions.allow.filter((x) => !allow.includes(x) || was.permissions?.allow?.includes(x));
		if ('defaultMode' in p && s.permissions?.defaultMode === p.defaultMode) { if (was.permissions?.defaultMode) s.permissions.defaultMode = was.permissions.defaultMode; else delete s.permissions.defaultMode; }
		if ('skipDangerousModePermissionPrompt' in p && !('skipDangerousModePermissionPrompt' in was)) delete s.skipDangerousModePermissionPrompt;
		if (s.permissions) { if (Array.isArray(s.permissions.allow) && !s.permissions.allow.length && !was.permissions?.allow) delete s.permissions.allow; if (!Object.keys(s.permissions).length && !was.permissions) delete s.permissions; }
	}
	for (const k of Object.keys(s)) if (k.startsWith('_wt')) delete s[k];
	return s;
}
const sorted = (v) => (Array.isArray(v) ? v.map(sorted) : v && typeof v === 'object' ? Object.fromEntries(Object.keys(v).sort().map((k) => [k, sorted(v[k])])) : v);
export const same = (a, b) => JSON.stringify(sorted(a)) === JSON.stringify(sorted(b));
/** A shell start file without the lines wikiTaTa added. */
export const shellWithoutUs = (t) => t.replace(/\n?\n\[ -f "[^"\n]*\/wikitata_env\.sh" \] && source "[^"\n]*\/wikitata_env\.sh"\n/g, '\n').replace(/^\n$/, '');

/** Waits until no program of ours runs any more: a check that is just ending would write its folder anew after it went. After 8 seconds it is ended. */
async function quiet(files) {
	const list = () => {
		const t = WIN ? run('powershell', ['-NoProfile', '-Command', "Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -like '*.claude*' } | ForEach-Object { \"$($_.ProcessId) $($_.CommandLine)\" }"]) : run('/bin/ps', ['-axww', '-o', 'pid=,command=', '-U', String(process.getuid())]);
		return String(t.stdout ?? '').split('\n').map((l) => /^\s*(\d+)\s+(.*)$/.exec(l)).filter(Boolean).filter(([, pid, cmd]) => Number(pid) !== process.pid && [...slash(cmd).matchAll(/\/\.claude\/([^"'\s]+)/g)].some((m) => files.has(m[1]) && slash(cmd).includes(`${slash(C)}/${m[1]}`))).map(([, pid]) => Number(pid));
	};
	for (const [ms, sig] of [[8000, 'SIGTERM'], [2000, 'SIGKILL'], [1000, null]]) {
		let left = list();
		for (const end = Date.now() + ms; left.length && Date.now() < end; left = list()) await new Promise((r) => setTimeout(r, 250));
		if (!left.length) return;
		if (sig) for (const pid of left) try { process.kill(pid, sig); } catch { /* ended by itself */ }
	}
}

// ── out ───────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
class Stop extends Error { constructor(why, detail) { super(detail); this.why = why; } }

export async function out({ dry = false } = {}) {
	const g = json(join(C, 'state/golden-installed.json')) ?? {}, list = json(LIST), kept = [];
	const was = list && !list.had ? list : null; // null = an older computer: only what the record names goes, each with a copy
	const spare = join(HOME_DIR, 'taken-out', new Date().toISOString().slice(0, 19).replace(/:/g, '-'));
	const did = (what) => { if (dry) say('would', what); return !dry; };
	const drop = (p) => { if (existsSync(p) && did(`remove ${p}`)) rmSync(p, { recursive: true, force: true }); };
	const put = (p, bytes) => { if (did(`write ${p}`)) { const t = `${p}.wt-new`; writeFileSync(t, bytes, { mode: statSync(p, { throwIfNoEntry: false })?.mode }); renameSync(t, p); } };
	const copyOf = (r) => read(join(B, 'claude', r));

	// 1. Work that still waits to be saved is sent first. While some waits, nothing is taken out.
	const journal = join(C, 'hooks/lib/journal.mjs');
	if (existsSync(journal) && existsSync(join(H, '.wikitata/journal'))) {
		if (!dry) run(process.execPath, [journal, 'replay'], { timeout: 60_000 });
		const waits = Number(json(join(H, '.wikitata/journal/state.json'))?.writes_waiting ?? 0);
		if (waits > 0) throw new Stop('offline', `${waits} pieces of work still wait to be saved`);
	}
	// 2. The server is told while the seat's own sign-in is still here, so nobody gets a message about missing parts. No answer is no obstacle.
	if (!dry) try {
		const { seatRpc } = await import(pathToFileURL(join(C, 'hooks/lib/seat-rpc.mjs')).href);
		await seatRpc('wt_setup_parts_taken_out', { p_device: String(read(join(C, '.device-id')) ?? '').trim() }, { timeoutMs: 8000 });
	} catch { /* an older server, or no sign-in left */ }

	// Which files are ours.
	const files = new Set(Array.isArray(g.files) ? g.files.map(slash) : []);
	// A set-up that broke off before it wrote its record: what is new since the list, in the folders the rules use. It goes with a copy.
	const broken = !!was && !files.size;
	if (broken) for (const r of walk(C, (p) => CLAUDES.test(p))) if (RULES_DIRS.test(r) && !(r in was.files && was.files[r] === sha(readFileSync(join(C, r))))) files.add(r);

	// 3. What runs by itself stops first: only jobs whose program is one of our files.
	if (MAC) for (const n of names(jobsDir)) {
		const p = join(jobsDir, n), t = String(read(p) ?? '');
		if (!/^com\.wikitata\..+\.plist$/.test(n) || was?.jobs.includes(n) || ![`${C}/`, `${H}/.wikitata/`].some((d) => t.includes(d))) continue;
		if (did(`stop ${n}`)) run('/bin/launchctl', ['bootout', `gui/${process.getuid()}/${n.slice(0, -6)}`]);
		drop(p);
	}
	if (MAC && was && !was.jobsDir && existsSync(jobsDir) && !names(jobsDir).length && did(`remove ${jobsDir}`)) rmdirSync(jobsDir);
	if (WIN) for (const j of WIN_JOBS) if (run('schtasks', ['/Query', '/TN', j]).status === 0 && did(`stop ${j}`)) { run('schtasks', ['/End', '/TN', j]); run('schtasks', ['/Delete', '/F', '/TN', j]); }
	if (!dry) await quiet(files);

	// 4. settings.json, so that no hook is asked for any more when its file goes.
	const ours = (cmd) => { const m = [...slash(cmd).matchAll(/\.claude\/([^"'\s]+)/g)].map((x) => x[1]); return m.some((r) => files.has(r) || r === 'bootstrap/wt-golden-bootstrap.mjs'); };
	const sp = join(C, 'settings.json'), cfg = json(sp);
	if (cfg) {
		const old = was && 'settings.json' in was.files ? copyOf('settings.json') : null, oldCfg = old ? JSON.parse(String(old)) : {}, next = settingsWithoutUs(cfg, ours, oldCfg);
		if (old && same(next, oldCfg)) put(sp, old); else if (!old && !Object.keys(next).length) drop(sp); else if (!same(next, cfg)) { put(sp, `${JSON.stringify(next, null, 2)}\n`); if (was) kept.push(sp); }
	} else if (existsSync(sp)) throw new Stop('unknown', 'settings.json cannot be read, so nothing was changed in it');

	// 5. Our files in ~/.claude. Changed since = the person's; without a hash in the record, the time of the last set-up decides.
	const applied = Date.parse(g.applied_at ?? '') || 0;
	const changed = (r, p) => { const h = g.file_sha256?.[r]; return h ? sha(readFileSync(p)) !== h : applied > 0 && statSync(p).mtimeMs > applied + 60_000; };
	const back = (r) => { const p = join(C, r); const old = was && r in was.files ? copyOf(r) : null; if (old) put(p, old); else if (was && r in was.files) kept.push(p); else drop(p); };
	const aside = (r) => { if ((was && !broken) || !did(`keep a copy of ${r}`)) return; const to = join(spare, r); mkdirSync(dirname(to), { recursive: true, mode: 0o700 }); copyFileSync(join(C, r), to); };
	for (const r of files) { const p = join(C, r); if (r === 'settings.json' || !existsSync(p)) continue; if (changed(r, p)) { kept.push(p); continue; } aside(r); back(r); }
	const md = join(C, 'CLAUDE.md');
	if (existsSync(md) && g.claude_md) {
		if (g.claude_md.sha256 && sha(readFileSync(md)) !== g.claude_md.sha256) { const to = join(C, 'CLAUDE.with-your-changes.md'); if (did(`rename CLAUDE.md`)) renameSync(md, to); kept.push(to); if (was && 'CLAUDE.md' in was.files) put(md, copyOf('CLAUDE.md')); }
		else { aside('CLAUDE.md'); back('CLAUDE.md'); }
	}
	// what our files wrote while they worked, and what the set-up wrote beside the record
	const loose = [...walk(join(C, 'state')).map((r) => `state/${r}`).filter((r) => !CLAUDES.test(r)), ...names(join(C, 'hooks')).filter((n) => /^(\.cacp-.*|.*\.log)$/.test(n)).map((n) => `hooks/${n}`), ...walk(join(C, 'bootstrap')).map((r) => `bootstrap/${r}`), '.device-id', 'wikitata_env.sh'];
	for (const r of loose) if (!(was && r in was.files)) drop(join(C, r)); else back(r);
	// links to our files, which the rules put where commands are found
	const bin = join(H, '.local/bin');
	for (const n of names(bin)) { const p = join(bin, n); try { if (lstatSync(p).isSymbolicLink() && slash(readlinkSync(p)).startsWith(`${slash(C)}/`) && files.has(slash(readlinkSync(p)).slice(slash(C).length + 1)) && did(`remove ${p}`)) unlinkSync(p); } catch { /* gone already */ } }
	// folders that are empty now and were not here before
	const had = new Set(Object.keys(was?.files ?? {}).flatMap((f) => f.split('/').slice(0, -1).map((_, i, a) => a.slice(0, i + 1).join('/'))));
	const empty = (d, r) => { let n = names(d); for (const x of n) { const p = join(d, x), q = r ? `${r}/${x}` : x; if (!CLAUDES.test(q) && lstatSync(p).isDirectory()) empty(p, q); } if (r && !had.has(r) && !names(d).length && did(`remove ${d}`)) rmdirSync(d); };
	const tops = new Set([...files, ...loose].filter((f) => f.includes('/')).map((f) => f.split('/')[0]));
	for (const t of tops) if (existsSync(join(C, t))) empty(join(C, t), t);

	// 6. git: a value that is still ours goes back to what it was.
	const git = (...a) => run('git', ['config', '--global', ...a]);
	const gc = join(H, '.gitconfig');
	for (const [k, v] of Object.entries(g.managed_git_config ?? {})) if (git('--get', k).stdout?.trim() === String(v.value) && did(`git ${k}`)) { if (v.previous == null) git('--unset', k); else git(k, String(v.previous)); }
	for (const v of Array.isArray(g.managed_push_rewrites) ? g.managed_push_rewrites : []) if (did(`git ${PUSH_KEY} ${v}`)) git('--fixed-value', '--unset-all', PUSH_KEY, String(v));
	if (!dry && existsSync(gc) && !readFileSync(gc, 'utf8').replace(/^\s*\[[^\]]*\]\s*$/gm, '').trim() && !(was && '.gitconfig' in was.shared)) rmSync(gc);
	for (const f of SHARED.slice(1, 5)) { const p = join(H, f), t = read(p)?.toString('utf8'); if (t == null) continue; const n = shellWithoutUs(t); if (n === t) continue; if (!n.trim() && was && !(f in was.shared)) drop(p); else put(p, n); }

	// 7. Our own entry in Claude Code, never the connector of the Claude account.
	if (ownMcp() && !(list?.mcp) && did('claude mcp remove wikitata')) run(WIN ? 'claude.exe' : 'claude', ['mcp', 'remove', 'wikitata', '-s', 'user']);

	// 8. Our own folders and logs, then the sign-ins of this computer, last.
	for (const n of names(H).filter((x) => OURS_HOME.test(x))) {
		const p = join(H, n), mine = (list?.home ?? []).filter((r) => r === n || r.startsWith(`${n}/`));
		if (!mine.length) { drop(p); continue; }
		if (!lstatSync(p).isDirectory()) continue;
		for (const r of walk(p)) if (!mine.includes(`${n}/${r}`)) drop(join(p, r));
		const bare = (d) => { for (const x of names(d)) if (lstatSync(join(d, x)).isDirectory()) { bare(join(d, x)); if (!names(join(d, x)).length && !dry) rmdirSync(join(d, x)); } }; bare(p);
	}
	for (const s of KEYCHAIN) if (MAC && !list?.keychain.includes(s) && inKeychain(s) && did(`keychain ${s}`)) run('/usr/bin/security', ['delete-generic-password', '-a', process.env.USER || '', '-s', s]);
	if (WIN) { for (const f of WIN_FILES) if (!list?.win.includes(f)) drop(f); for (const d of [APPDATA, PROGRAMDATA]) if (existsSync(d) && !names(d).length && !dry) rmdirSync(d); }
	drop(join(HOME_DIR, 'added/rules')); if (was) drop(B);
	for (const k of kept) say('kept', k);
	if (existsSync(spare)) say('copies', spare);
}

const me = process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url));
if (me) {
	const [cmd] = process.argv.slice(2);
	try {
		if (cmd === 'before') console.error(`before: ${before()}`);
		else if (cmd === 'out') await out({ dry: process.argv.includes('--dry') });
		else { console.error('wt-take-out.mjs before | out [--dry]'); process.exit(2); }
	} catch (e) { say('why', e.why ?? (e.code === 'EACCES' || e.code === 'EPERM' ? 'permission' : e.code === 'ENOSPC' ? 'space' : 'unknown')); say('detail', String(e.message).split('\n')[0].slice(0, 200)); process.exit(1); }
}
