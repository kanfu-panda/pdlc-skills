const test = require('node:test');
const assert = require('node:assert');
const { toCsv } = require('../src/index.js');

test('导出空列表时只有表头', () => {
  assert.strictEqual(toCsv([]), 'id,amount_cents,status');
});
