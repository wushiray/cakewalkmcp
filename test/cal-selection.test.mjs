import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { calPlan, calHelp } from '../lib/cal-script.js';

// Execute the actual orchestration function with an in-memory DAW boundary.
// Never load the bridge, write a CAL file or send a Windows message here.
function fixture() {
  const source = readFileSync(new URL('../lib/cal-script.js', import.meta.url), 'utf8')
    .replace(/\r\n/g, '\n');
  const start = source.indexOf('export async function openForScript(');
  assert.notEqual(start, -1);
  const end = source.indexOf('\n}\n', start) + 2;
  const commands = [];
  const inputs = [];
  const programs = ['transpose', 'scaleVelocity', 'setDuration'];
  const dependencies = {
    CAL_PROGRAMS: Object.fromEntries(programs.map(p => [p, { needsSelection: true }])),
    GENERATORS: Object.fromEntries(programs.map(p => [p, args => {
      inputs.push({ program: p, args }); return '; test-only source';
    }])),
    requireDocument: async () => {},
    scriptNameFor: p => p + '.CAL',
    writeScript: () => ({ path: 'fixture-only' }),
    runCommand: async id => { commands.push(id); return { posted: true }; },
    sleep: async () => {},
    CAL_COMMAND: { cmdId: 0x806A },
    RUN_CAL_DIALOG: {},
  };
  const open = new Function(...Object.keys(dependencies),
    source.slice(start, end).replace('export ', '') + '; return openForScript;'
  )(...Object.values(dependencies));
  return { open, commands, inputs };
}

for (const [program, args] of [
  ['transpose', { semitones: 2 }],
  ['scaleVelocity', { percent: 85 }],
  ['setDuration', { percent: 120 }],
]) {
  test(`${program}: selectFirst:false never posts select-all`, async () => {
    const f = fixture();
    const result = await f.open(program, args, { selectFirst: false, waitMs: 0 });
    assert.deepEqual(f.commands, [0x806A]);
    assert.deepEqual(f.inputs, [{ program, args }]);
    assert.equal(result.selectionRequested, null);
    assert.equal(result.selectionConfirmed, false);
  });
}

test('omitting selectFirst still posts select-all; callers must opt out explicitly', async () => {
  const f = fixture();
  const result = await f.open('transpose', { semitones: 2 }, { waitMs: 0 });
  assert.deepEqual(f.commands, [0x804C, 0x806A]);
  assert.match(result.selectionRequested, /选择 > 全部/);
  assert.equal(result.selectionConfirmed, false);
});

for (const [program, args] of [
  ['transpose', { semitones: 2 }],
  ['scaleVelocity', { percent: 85 }],
  ['setDuration', { percent: 120 }],
]) {
  test(`${program}: applying the plan's partial-edit arguments preserves selection`, async () => {
    const plan = calPlan(program, args);
    assert.equal(plan.selection.required, true);
    assert.equal(plan.selection.selectAllByDefault, true);
    assert.equal(plan.selection.confirmed, false);
    const f = fixture();
    await f.open(program, args, { ...plan.selection.preserveCurrentSelectionArguments, waitMs: 0 });
    assert.deepEqual(f.commands, [0x806A]);
    assert.deepEqual(f.inputs, [{ program, args }]);
  });
}

test('a track operation plan does not imply a note selection or select-all', () => {
  const plan = calPlan('renameTrack', { trackIndex: 2, name: 'Demo' });
  assert.equal(plan.selection.required, false);
  assert.equal(plan.selection.selectAllByDefault, false);
  assert.equal(plan.selection.preserveCurrentSelectionArguments, null);
  assert.equal(plan.selection.confirmed, false);
  assert.match(calHelp().howToRun.find(s => s.step === 2).why, /selectFirst:false/);
});
