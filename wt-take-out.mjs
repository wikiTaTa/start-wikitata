#!/usr/bin/env node
// Takes wikiTaTa's rules and checks off this computer again. One file for Mac, Windows and Linux; setup.sh and onboard-windows.ps1 call it.
//   node wt-take-out.mjs before        right before the rules go in, once: what is here now, with a copy of the person's own files
//   node wt-take-out.mjs out [--dry]   takes out what wikiTaTa put here; --dry only says what it would do
// The law: what was here before comes back as it was, what the person changed since stays, and nothing that is not ours is touched:
// no chat, no project, no sign-in of Claude, no connector of the Claude account. It can run again after it stopped half way.
// Answers are `wt:key=value` lines: wt:kept=<path> for a file that stays because the person changed it, wt:unsent=<path>
// for words of the person that wikiTaTa never got; wt:why= and exit 1 when nothing was
// taken out. It never prints a secret, and never puts one into a command line.
import { createHash } from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { closeSync, copyFileSync, cpSync, existsSync, lstatSync, mkdirSync, openSync, readFileSync, readdirSync, readlinkSync, realpathSync, renameSync, rmSync, rmdirSync, statSync, statfsSync, unlinkSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { dirname, join, relative } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const WIN = process.platform === 'win32', MAC = process.platform === 'darwin', LINUX = process.platform === 'linux', H = homedir(), C = join(H, '.claude');
export const HOME_DIR = WIN ? join(process.env.LOCALAPPDATA || join(H, 'AppData/Local'), 'wikitata') : join(H, '.local/share/wikitata');
const B = join(HOME_DIR, 'before'), LIST = join(B, 'list.json');
const KEYCHAIN = ['WT_CACP_TOKEN', 'wt-selfheal-token', 'WT_SEAT_SIGNING_KEY'];
const APPDATA = join(process.env.APPDATA || join(H, 'AppData/Roaming'), 'wikitata'), PROGRAMDATA = join(process.env.PROGRAMDATA || 'C:/ProgramData', 'wikitata');
const WIN_FILES = [join(APPDATA, 'wt-cacp.dpapi'), join(APPDATA, 'WT_SEAT_SIGNING_KEY.dpapi'), join(PROGRAMDATA, 'selfheal-token.dpapi'), join(PROGRAMDATA, 'selfheal.json')];
/** Linux: what onboard-linux.sh writes into its own folder. The sign-in is written before the list, so none of these is ever counted as the person's. */
const LINUX_FILES = ['apt.log', 'cacp-token', 'install.jsonl', 'ports.json', 'seat-audit-last.json', 'secrets', 'selfheal-token', 'selfheal.json', 'wt-connect.sh', 'wt-seat-verify.mjs'].map((f) => join(H, '.config/wikitata', f));
const LINGER = `/var/lib/systemd/linger/${process.env.USER || process.env.LOGNAME || ''}`;
const BOOT = 'bootstrap/wt-golden-bootstrap.mjs', ENV_FILE = 'wikitata_env.sh';
/** Places in ~/.claude that only our own files write to. */
const OUR_PLACES = ['code-index', 'wt-cloud', '.wt-sb-url'];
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
const inKeychain = (s) => LINUX ? run('secret-tool', ['lookup', 'service', 'wikitata', 'key', s], { stdio: ['ignore', 'ignore', 'ignore'] }).status === 0 : MAC && run('/usr/bin/security', ['find-generic-password', '-a', process.env.USER || '', '-s', s]).status === 0;
const ownMcp = () => !!json(join(H, '.claude.json'))?.mcpServers?.wikitata;
const jobsDir = join(H, 'Library/LaunchAgents'), unitsDir = join(H, '.config/systemd/user');

// ── before ────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
export function before() {
	if (existsSync(LIST)) return 'there already';
	// rules that are here already came another way: there is no "before" to go back to, and the list says so
	const had = existsSync(join(C, 'state/golden-installed.json'));
	const list = { v: 1, at: new Date().toISOString(), had, claude: existsSync(C), files: {}, shared: {}, home: names(H).filter((n) => OURS_HOME.test(n)).flatMap((n) => (lstatSync(join(H, n)).isDirectory() ? walk(join(H, n)).map((r) => `${n}/${r}`) : [n])),
		places: OUR_PLACES.filter((n) => existsSync(join(C, n))), jobs: names(LINUX ? unitsDir : jobsDir), jobsDir: existsSync(jobsDir), keychain: LINUX ? [] : KEYCHAIN.filter(inKeychain), win: WIN ? WIN_FILES.filter(existsSync) : [], linger: LINUX && existsSync(LINGER), mcp: ownMcp() };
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
/** A shell start file without the lines wikiTaTa added: the set-up's, and the one the rules add when their commands are not found. */
export const shellWithoutUs = (t) => t.replace(/\n?\n\[ -f "[^"\n]*\/wikitata_env\.sh" \] && source "[^"\n]*\/wikitata_env\.sh"\n/g, '\n').replace(/\n?# wikiTaTa golden: [^\n]*\nexport PATH="\$HOME\/\.local\/bin:\$PATH"\n/g, '').replace(/^\n$/, '');
/** ~/.ssh/config without the block the rules keep between their two marks. */
export const sshWithoutUs = (t) => t.replace(/# >>> wikiTaTa golden: [\s\S]*?# <<< wikiTaTa golden <<<\n?\n?/g, '');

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

const withoutUs = (f, t) => (f === '.ssh/config' ? sshWithoutUs(t) : shellWithoutUs(t));

// ── out ───────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
class Stop extends Error { constructor(why, detail) { super(detail); this.why = why; } }

/** Everything that can stop the run is looked at here, before the first change. */
function lookFirst(was, g) {
	const sp = join(C, 'settings.json'), record = join(C, 'state/golden-installed.json'), stop = (why, what) => { throw new Stop(why, `${what}, so nothing was changed`); };
	if (existsSync(sp) && !json(sp)) stop('unknown', 'settings.json cannot be read');
	if (existsSync(LIST) && !json(LIST)) stop('unknown', 'the list of what was here before cannot be read');
	if (existsSync(record) && !json(record)) stop('unknown', 'the record of the rules cannot be read');
	for (const [name, all] of was ? [['claude', was.files], ['home', was.shared]] : []) for (const [f, h] of Object.entries(all)) { const b = read(join(B, name, f)); if (h && b && sha(b) !== h) stop('unknown', `the copy of ${f} is not whole`); }
	// room for the copies, and the right to write where something changes
	const J = join(H, '.wikitata/journal'), size = (root, skip) => walk(root, skip).reduce((n, r) => n + lstatSync(join(root, r)).size, 0);
	mkdirSync(HOME_DIR, { recursive: true });
	const disk = statfsSync(HOME_DIR); if (disk.bavail * disk.bsize < size(C, (r) => CLAUDES.test(r) || r === 'state') + size(J) + (20 << 20)) stop('space', 'there is no room for the copies');
	const shell = SHARED.slice(1).filter((f) => { const t = read(join(H, f))?.toString('utf8'); return t != null && withoutUs(f, t) !== t; }).map((f) => join(H, f));
	const jobs = names(jobsDir).some((n) => n.startsWith('com.wikitata.')) ? [jobsDir] : [];
	const dirs = [HOME_DIR, C, ...walk(C, (r) => CLAUDES.test(r)).map((r) => dirname(join(C, r))), ...jobs, ...shell.map((f) => dirname(f))];
	for (const d of new Set(dirs)) { if (!existsSync(d)) continue; const t = join(d, `.wt-try-${process.pid}`); try { writeFileSync(t, ''); rmSync(t); } catch (e) { stop(e.code === 'ENOSPC' ? 'space' : 'permission', `${d} cannot be written`); } }
	for (const f of [sp, join(C, 'CLAUDE.md'), ...shell, ...(Object.keys(g.managed_git_config ?? {}).length ? [join(H, '.gitconfig')] : [])]) if (existsSync(f)) try { closeSync(openSync(f, 'r+')); } catch { stop('permission', `${f} cannot be written`); }
}

/** The person's work that wikiTaTa has not got yet: { waits, kept }. kept = writes that were refused or held back, or a journal nobody can count. */
async function unsent(dry) {
	const J = join(H, '.wikitata/journal'), lib = join(C, 'hooks/lib/journal.mjs');
	if (!walk(J).some((r) => !/^(state\.json|\.stuck\.json|\.replay\.lock.*)$/.test(r))) return { waits: 0, kept: false };
	if (!existsSync(lib)) return { waits: 0, kept: true };
	const sent = dry ? 0 : run(process.execPath, [lib, 'replay'], { timeout: 60_000 }).status, told = Number(json(join(J, 'state.json'))?.writes_waiting) || 0;
	try { // counted in the journal itself: `replay` also ends well when another one is running and it sent nothing
		const { scanJournal } = await import(pathToFileURL(lib).href), a = scanJournal(J), b = scanJournal(join(J, 'settled'));
		const torn = names(J).filter((n) => n.endsWith('.jsonl')).some((n) => readFileSync(join(J, n), 'utf8').split('\n').some((l) => { if (!l.trim()) return false; try { JSON.parse(l); return false; } catch { return true; } }));
		return { waits: Math.max(told, a.waiting.length + b.waiting.filter((w) => !a.acked.has(w.client_uuid)).length), kept: torn || sent !== 0 || a.dead.size + a.held.size + b.dead.size + b.held.size > 0 };
	} catch { return { waits: told, kept: true }; } // it does not run: nobody can say, so it is kept
}

export async function out({ dry = false } = {}) {
	const g = json(join(C, 'state/golden-installed.json')) ?? {}, list = json(LIST), kept = [];
	const was = list && !list.had ? list : null; // null = an older computer: only what the record names goes, each with a copy
	const spare = join(HOME_DIR, 'taken-out', new Date().toISOString().slice(0, 19).replace(/:/g, '-'));
	const did = (what) => { if (dry) say('would', what); return !dry; };
	const drop = (p) => { if (existsSync(p) && did(`remove ${p}`)) rmSync(p, { recursive: true, force: true }); };
	const put = (p, bytes) => { if (did(`write ${p}`)) { const t = `${p}.wt-new`; writeFileSync(t, bytes, { mode: statSync(p, { throwIfNoEntry: false })?.mode }); renameSync(t, p); } };
	const copyOf = (r) => read(join(B, 'claude', r));

	// 1. Before the first change: can it go through to the end, and does work still wait to be saved? While some waits, nothing is taken out.
	lookFirst(was, g);
	const work = await unsent(dry);
	if (work.waits > 0) throw new Stop('offline', `${work.waits} pieces of work still wait to be saved, so nothing was taken out`);
	// The call to the server needs our own code and this computer's sign-in: loaded now, made at the end, when it is true.
	const device = String(read(join(C, '.device-id')) ?? '').trim();
	const rpc = dry ? null : await import(pathToFileURL(join(C, 'hooks/lib/seat-rpc.mjs')).href).then((m) => m.seatRpc, () => null);

	// 2. Which files are ours.
	const files = new Set(Array.isArray(g.files) ? g.files.map(slash) : []);
	// A set-up that broke off before it wrote its record: what is new since the list, in the folders the rules use. It goes with a copy.
	const broken = !!was && !files.size;
	if (broken) for (const r of walk(C, (p) => CLAUDES.test(p))) if (RULES_DIRS.test(r) && !(r in was.files && was.files[r] === sha(readFileSync(join(C, r))))) files.add(r);
	const ours = (cmd) => [...slash(cmd).matchAll(/\.claude\/([^"'\s]+)/g)].map((x) => x[1]).some((r) => files.has(r) || r === BOOT);
	// What our files write while they work: a name is ours only when our own code names it. Everything else stays where it is.
	const code = [...files, BOOT].filter((r) => /\.(m?js|sh|ps1|py)$/.test(r) || !/\.[a-z]+$/.test(r)).map((r) => read(join(C, r))).filter(Boolean).join('\n');
	const seen = new Map(), named = (stem) => { if (!seen.has(stem)) seen.set(stem, ['"', "'", '`', '/', '}'].some((q) => code.includes(q + stem))); return seen.get(stem); }; // remembered: a long-used computer has tens of thousands of these
	const written = (name) => {
		const stem = name.replace(/([0-9a-f]{8}-[0-9a-f]{4}-|(?<=-)[0-9a-f]{12}|\d{4,}).*$/i, '').replace(/\.(tmp|new|lock)\.?$/, '');
		if (stem.length > 3 && named(stem)) return true;
		// "<two words or more>-<chat>": our code names the beginning, with its dash
		for (let t = name; (t = t.replace(/[^-]+-?$/, '')) && /^[a-z]+-[a-z]+.*-$/.test(t);) if (named(t)) return true;
		return false;
	};
	// A place with one of our names that stood here before the first set-up is the person's, with everything in it.
	const theirs = (n) => !!list?.places?.includes(n) || !!was && Object.keys(was.files).some((f) => f === n || f.startsWith(`${n}/`));
	const LAST = ['state/golden-installed.json', '.device-id'], earlier = Object.fromEntries(LAST.map((r) => [r, copyOf(r)]));
	const loose = () => [...walk(join(C, 'state')).map((r) => `state/${r}`).filter((r) => !CLAUDES.test(r) && !LAST.includes(r) && written(r.split('/')[1])), ...names(join(C, 'hooks')).filter((n) => /^\.cacp-/.test(n) || (/\.log$/.test(n) && written(n))).map((n) => `hooks/${n}`),
		...walk(join(C, 'bootstrap')).map((r) => `bootstrap/${r}`).filter((r) => r === BOOT || written(r.split('/')[1])), ...(existsSync(join(C, ENV_FILE)) ? [ENV_FILE] : []),
		...OUR_PLACES.filter((n) => !theirs(n)).flatMap((n) => { const s = lstatSync(join(C, n), { throwIfNoEntry: false }); return !s ? [] : s.isDirectory() ? walk(join(C, n)).map((r) => `${n}/${r}`) : [n]; })];

	// 3. What runs by itself stops first: only jobs whose program is one of our files.
	if (MAC) for (const n of names(jobsDir)) {
		const p = join(jobsDir, n), t = String(read(p) ?? '');
		if (!/^com\.wikitata\..+\.plist$/.test(n) || was?.jobs.includes(n) || ![`${C}/`, `${H}/.wikitata/`].some((d) => t.includes(d))) continue;
		if (did(`stop ${n}`)) run('/bin/launchctl', ['bootout', `gui/${process.getuid()}/${n.slice(0, -6)}`]);
		drop(p);
	}
	if (MAC && was && !was.jobsDir && existsSync(jobsDir) && !names(jobsDir).length && did(`remove ${jobsDir}`)) rmdirSync(jobsDir);
	if (WIN) for (const j of WIN_JOBS) if (run('schtasks', ['/Query', '/TN', j]).status === 0 && did(`stop ${j}`)) { run('schtasks', ['/End', '/TN', j]); run('schtasks', ['/Delete', '/F', '/TN', j]); }
	if (LINUX) for (const n of names(unitsDir)) {
		const p = join(unitsDir, n), t = String(read(p) ?? '');
		if (!/^(wt|wikitata|com\.wikitata)[-.].+\.(service|timer)$/.test(n) || was?.jobs.includes(n) || ![`${C}/`, '%h/.claude/', '%h/.wikitata/', `${H}/.wikitata/`, `${H}/.config/wikitata/`].some((d) => t.includes(d))) continue;
		if (did(`stop ${n}`)) run('systemctl', ['--user', 'disable', '--now', n]);
		drop(p);
	}
	if (LINUX && was && !was.linger && existsSync(LINGER) && did('switch off that programs run while nobody is signed in')) run('loginctl', ['disable-linger']);
	if (!dry) await quiet(files);

	// 4. settings.json, so that no hook is asked for any more when its file goes.
	const sp = join(C, 'settings.json'), cfg = json(sp);
	if (cfg) {
		const old = was && 'settings.json' in was.files ? copyOf('settings.json') : null, oldCfg = old ? JSON.parse(String(old)) : {}, next = settingsWithoutUs(cfg, ours, oldCfg);
		if (old && same(next, oldCfg)) put(sp, old); else if (!old && !Object.keys(next).length) drop(sp); else if (!same(next, cfg)) { put(sp, `${JSON.stringify(next, null, 2)}\n`); if (was) kept.push(sp); }
	}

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
	const tops = new Set([...files, ...loose(), ...LAST].filter((f) => f.includes('/')).map((f) => f.split('/')[0]));
	const sweep = () => { for (const r of loose()) { if (was && r in was.files) { back(r); continue; } if (!was && OUR_PLACES.includes(r.split('/')[0])) aside(r); drop(join(C, r)); } }; // without a list nobody knows whose such a place was: a copy stays
	sweep();
	// links to our files, which the rules put where commands are found
	const bin = join(H, '.local/bin');
	for (const n of names(bin)) { const p = join(bin, n); try { if (lstatSync(p).isSymbolicLink() && slash(readlinkSync(p)).startsWith(`${slash(C)}/`) && files.has(slash(readlinkSync(p)).slice(slash(C).length + 1)) && did(`remove ${p}`)) unlinkSync(p); } catch { /* gone already */ } }

	// 6. git: a value that is still ours goes back to what it was.
	const git = (...a) => run('git', ['config', '--global', ...a]);
	const gc = join(H, '.gitconfig');
	for (const [k, v] of Object.entries(g.managed_git_config ?? {})) if (git('--get', k).stdout?.trim() === String(v.value) && did(`git ${k}`)) { if (v.previous == null) git('--unset', k); else git(k, String(v.previous)); }
	for (const v of Array.isArray(g.managed_push_rewrites) ? g.managed_push_rewrites : []) if (did(`git ${PUSH_KEY} ${v}`)) git('--fixed-value', '--unset-all', PUSH_KEY, String(v));
	if (!dry && existsSync(gc) && !readFileSync(gc, 'utf8').replace(/^\s*\[[^\]]*\]\s*$/gm, '').trim() && !(was && '.gitconfig' in was.shared)) rmSync(gc);
	for (const f of SHARED.slice(1)) { const p = join(H, f), t = read(p)?.toString('utf8'); if (t == null) continue; const n = withoutUs(f, t); if (n === t) continue; if (!n.trim() && was && !(f in was.shared)) drop(p); else put(p, n); }
	// folders in ~/git whose address the rules changed so that they fetch through one of our files: the earlier address comes back
	for (const n of names(join(H, 'git'))) {
		const cfg = join(H, 'git', n, '.git/config'), own = (...a) => run('git', ['config', '--file', cfg, ...a]);
		if (!existsSync(cfg) || !String(read(cfg)).includes('hooks/lib/wt-git-ssh') || !did(`git address of ${n}`)) continue;
		const earlier = own('--get', 'wt.previousOriginUrl').stdout?.trim(), now = own('--get', 'remote.origin.url').stdout?.trim(), path = (u) => /[:/]([^:/]+\/[^/]+?)(\.git)?$/.exec(u ?? '')?.[1];
		if (earlier && path(earlier) === path(now)) own('remote.origin.url', earlier);
		for (const k of ['core.sshCommand', 'ssh.variant', 'wt.previousOriginUrl']) own('--unset', k);
		if (!own('--get-regexp', '^wt\\.').stdout) own('--remove-section', 'wt'); if (!own('--get-regexp', '^ssh\\.').stdout) own('--remove-section', 'ssh');
	}

	// 7. Our own entry in Claude Code, never the connector of the Claude account.
	if (ownMcp() && !(list?.mcp) && did('claude mcp remove wikitata')) run(WIN ? 'claude.exe' : 'claude', ['mcp', 'remove', 'wikitata', '-s', 'user']);

	// 8. The person's words that wikiTaTa never got go to a place of their own before the journal goes.
	if (work.kept) {
		const from = join(H, '.wikitata/journal'), to = join(spare, 'not-sent');
		if (did(`keep ${from}`)) { mkdirSync(spare, { recursive: true, mode: 0o700 }); cpSync(from, to, { recursive: true }); for (const r of walk(from)) if (sha(readFileSync(join(from, r))) !== sha(readFileSync(join(to, r)))) throw new Stop('space', 'the copy of the words that were not sent is not whole'); }
		say('unsent', to);
	}

	// 9. The parts are out: now the server hears it, so nobody gets a message about missing parts. No answer is no obstacle.
	if (rpc) try { await rpc('wt_setup_parts_taken_out', { p_device: device }, { timeoutMs: 8000 }); } catch { /* an older server, or no sign-in left */ }
	if (!dry) sweep(); // the call may have written a line of its own

	// 10. Our own folders and logs, then the sign-ins of this computer.
	for (const n of names(H).filter((x) => OURS_HOME.test(x))) {
		const p = join(H, n), mine = (list?.home ?? []).filter((r) => r === n || r.startsWith(`${n}/`));
		if (!mine.length) { drop(p); continue; }
		if (!lstatSync(p).isDirectory()) continue;
		for (const r of walk(p)) if (!mine.includes(`${n}/${r}`)) drop(join(p, r));
		const bare = (d) => { for (const x of names(d)) if (lstatSync(join(d, x)).isDirectory()) { bare(join(d, x)); if (!names(join(d, x)).length && !dry) rmdirSync(join(d, x)); } }; bare(p);
	}
	for (const k of KEYCHAIN) {
		if (list?.keychain.includes(k) || !inKeychain(k) || !did(`keychain ${k}`)) continue;
		if (MAC) run('/usr/bin/security', ['delete-generic-password', '-a', process.env.USER || '', '-s', k]); else run('secret-tool', ['clear', 'service', 'wikitata', 'key', k]);
	}
	const own = WIN ? WIN_FILES : LINUX ? LINUX_FILES : [];
	for (const f of own) if (!list?.win.includes(f)) drop(f);
	for (const d of new Set(own.map((f) => dirname(f)))) if (existsSync(d) && !names(d).length && !dry) rmdirSync(d);

	// 11. The list and the record go last: a run that broke off before this line starts anew with both.
	drop(join(HOME_DIR, 'added/rules')); if (was) drop(B);
	for (const r of LAST) if (existsSync(join(C, r))) { if (earlier[r]) put(join(C, r), earlier[r]); else drop(join(C, r)); }
	// folders that are empty now and were not here before
	const had = new Set(Object.keys(was?.files ?? {}).flatMap((f) => f.split('/').slice(0, -1).map((_, i, a) => a.slice(0, i + 1).join('/'))));
	const empty = (d, r) => { for (const x of names(d)) { const p = join(d, x), q = `${r}/${x}`; if (!CLAUDES.test(q) && lstatSync(p).isDirectory()) empty(p, q); } if (!had.has(r) && !names(d).length && did(`remove ${d}`)) rmdirSync(d); };
	for (const t of tops) if (existsSync(join(C, t))) empty(join(C, t), t);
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
