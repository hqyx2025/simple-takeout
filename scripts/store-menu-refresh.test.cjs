const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.join(process.env.DEVECO_HOME || 'C:/Program Files/Huawei/DevEco Studio', 'tools/ohpm/node_modules/typescript'));
const test = require('node:test');
const source = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/components/store/StoreDetailContent.ets'), 'utf8');
const keySource = source.slice(source.indexOf('LazyForEach(this.goodsDataSource')).match(/}, (\(item: GoodsItem\) => [^\n]+)\)\s*\n/)[1];
const compiled = ts.transpileModule('exports.key = ' + keySource, { compilerOptions: { target: ts.ScriptTarget.ES2020 } }).outputText;
const api = {};
require('node:vm').runInNewContext(compiled, { exports: api });
const row = { id: 30, name: '香菇黄焖鸡米饭', price: 22, description: '搭配米饭', image: 'a.jpg', specs: [{ id: 1, price: 22 }] };
test('unchanged menu data reuses the row', () => {
  assert.equal(api.key(row), api.key(structuredClone(row)));
});
for (const [field, value] of Object.entries({id: 31, name: '青椒黄焖鸡米饭', price: 23, image: 'b.jpg', description: '微辣', specs: [{id: 1, price: 23}]})) {
  test('a change to ' + field + ' refreshes the menu row', () => {
    assert.notEqual(api.key(row), api.key({...row, [field]: value}));
  });
}
