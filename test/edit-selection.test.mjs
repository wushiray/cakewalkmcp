import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { EDIT_COMMANDS, classifyEditResult, requireWindowList } from '../lib/edit.js';
import { quantizePlan, transposePlan } from '../lib/note-edit.js';

// Run actual orchestration functions against a memory-only process boundary.
function fixture() {
  const source = readFileSync(new URL('../lib/edit.js', import.meta.url), 'utf8')
    .replace(/\r\n/g, '\n');
  function extract(name) {
    const start = source.indexOf(`export async function ${name}(`);
    assert.notEqual(start, -1);
    const end = source.indexOf('\n}\n', start);
    assert.notEqual(end, -1);
    return source.slice(start, end + 2).replace('export ', '');
  }
  const commands = [];
  const deps = {
    EDIT_COMMANDS, classifyEditResult, requireWindowList,
    documentState: async () => ({ projectOpen: true }),
    call: async () => ({ allWindows: [] }),
    runCommand: async id => { commands.push(id); return { posted: true }; },
    setTimeout: fn => fn(),
  };
  const edit = new Function(...Object.keys(deps),
    extract('withSelection') + '\n' + extract('edit') + '\nreturn edit;'
  )(...Object.values(deps));
  return { edit, commands };
}

for (const plan of [quantizePlan(), transposePlan({ semitones: 2 })]) {
  test(`${plan.command} plan preserves the selection when executed`, async () => {
    assert.equal(plan.tool, 'cw_edit');
    assert.equal(plan.selection.selectAllByDefault, true);
    assert.equal(plan.selection.confirmed, false);
    const f = fixture();
    const r = await f.edit(plan.command, plan.selection.preserveCurrentSelectionArguments);
    assert.deepEqual(f.commands, [EDIT_COMMANDS[plan.command].cmdId]);
    assert.equal(r.selectionConfirmed, false);
    assert.match(r.selectionRequested, /not attempted/);
  });
}

test('default cw_edit still selects all before opening the dialog', async () => {
  const f = fixture();
  const r = await f.edit('quantize');
  assert.deepEqual(f.commands, [0x804C, EDIT_COMMANDS.quantize.cmdId]);
  assert.equal(r.selectionConfirmed, false);
  assert.match(r.selectionRequested, /选择 > 全部/);
});
