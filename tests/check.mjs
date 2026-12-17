// Node 18+, Luau CLI, luau-lsp and Tern. No package install or network access.
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

process.chdir(fileURLToPath(new URL('..', import.meta.url)));
const scratch = mkdtempSync(join(tmpdir(), 'annotate-'));
const read = path => readFileSync(path, 'utf8');
const run = (cmd, ...args) => execFileSync(cmd, args, { stdio: 'inherit' });
const modules = readdirSync('.').filter(name => name.endsWith('.luau'));
// The CLI isolates require environments. Bind the test window to each real
// module lexically, without modifying the plugin or adding test hooks to it.
function bundle(load, files) {
  return `local function plugin(tern)
    local modules, cache = {}, {}
    ${files.map(file => `modules["./${file.slice(0, -5)}"] = function(require)\n${load(file)}\nend`).join('\n')}
    local function requireModule(name)
      if not cache[name] then cache[name] = modules[name](requireModule) end
      return cache[name]
    end
    return requireModule
  end`;
}
function luau(name, code) {
  const path = join(scratch, name + '.luau');
  writeFileSync(path, code);
  run('luau', path);
}
try {
  if (process.argv[2] === '--bench') {
    const rev = process.argv[3] || '26e50be';
    const files = ['core.luau', 'nodes.luau', 'view.luau', 'anchor.luau'];
    const old = file => execFileSync('git', ['show', `${rev}:${file}`], { encoding: 'utf8' });
    luau('bench', `${bundle(old, files)}\nlocal original = plugin\n${bundle(read, files)}\n${read('tests/bench.luau')}`);
  } else {
    run('tern', 'plugin', 'types', scratch);
    const sdk = join(scratch, 'tern.d.luau');
    // The exact generated 0.9.58 fixture, normalized for Windows checkouts.
    const hash = createHash('sha256').update(read(sdk).replaceAll('\r\n', '\n')).digest('hex');
    if (hash !== '4b8bf2cd46ff408228b8da160991b5564e525a5181151deb577a672ca9bdf1fd') {
      throw new Error(`Tern SDK drift (${hash}); review generated definitions before updating the 0.9.58 pin`);
    }
    // 0.9.58 declares PaneEvent twice (UI event vs. window lifecycle).
    // Disambiguate the latter only in this disposable copy. Solver v2 also
    // rejects the SDK's recursive Awaitable<T> / WindowCx definition.
    // Tern also exposes Luau's sandboxed loadstring (concepts/runtime).
    const defs = read(sdk).replace(/export type PaneEvent = \{(?=\s*--- Pane id\.)/, 'export type WindowPaneEvent = {');
    writeFileSync(sdk, defs + '\ndeclare loadstring: (string, string?) -> (((...any) -> any)?, string?)\n');
    luau('tests', `${bundle(read, modules)}\n${read('tests/reviews.luau')}`);
    run('luau-lsp', 'analyze', '--platform', 'standard', '--flag:LuauSolverV2=false', '--definitions', `@tern=${sdk}`, ...modules);
  }
} finally {
  rmSync(scratch, { recursive: true, force: true });
}
