// door_app_r2: lock record -> Door activity line. All digits here are made up.
import { assert, assertEquals } from 'jsr:@std/assert@1';
import { doorRec } from './ttlock.ts';

Deno.test('a wrong code drops the typed digits', () => {
  for (const x of [{ recordType: 4, success: 0, keyboardPwd: '0000', lockDate: 5 }, { recordType: 48, success: 0, keyboardPwd: '0000', lockDate: 5 }]) {
    const r = doorRec(x)!;
    assertEquals([r.action, r.method], ['failed', 'passcode']);
    assert(!JSON.stringify(r).includes('0000'));
  }
});

Deno.test('open, close and ignored types', () => {
  assertEquals(doorRec({ recordType: 4, success: 1, keyboardPwd: '0000', lockDate: 7 }), { id: '7-4-1', at_ms: 7, action: 'open', method: 'passcode', code: '0000' });
  assertEquals(doorRec({ recordType: 7, success: 1, keyboardPwd: '0000', lockDate: 7 }), { id: '7-7-1', at_ms: 7, action: 'open', method: 'card' });
  assertEquals(doorRec({ recordType: 45, success: 1, lockDate: 7 }), { id: '7-45-1', at_ms: 7, action: 'close', method: 'auto' });
  for (const x of [{ recordType: 30, success: 1, lockDate: 7 }, { recordType: 7, success: 0, lockDate: 7 }, { recordType: 1, success: 1 }]) assertEquals(doorRec(x), null);
});
