import test from 'node:test';
import assert from 'node:assert/strict';
import {createHash, webcrypto} from 'node:crypto';
import {drawRows, loadContacts, pkce, validateConfig} from '../web/viewer.mjs';

const AWS = {mode: 'aws', api: 'https://fixture123.execute-api.us-east-1.amazonaws.com',
  cognito: 'https://fixture-test.auth.us-east-1.amazoncognito.com', clientId: 'examplefixtureid'};

test('local and hosted build have exact distinct loopback origins', () => {
  assert.equal(validateConfig(AWS, 'http://localhost:8766'), AWS);
  assert.throws(() => validateConfig(AWS, 'http://127.0.0.1:8766'));
  assert.throws(() => validateConfig({...AWS, api: 'http://fixture.test'}, 'http://localhost:8766'));
  assert.throws(() => validateConfig({...AWS, cognito: 'https://fixture.auth.us-east-1.amazoncognito.com.evil.test'}, 'http://localhost:8766'));
  assert.equal(validateConfig({mode: 'local', api: 'http://127.0.0.1:8765'}, 'http://127.0.0.1:8766').mode, 'local');
});
test('malicious fixture strings stay literal DOM text', () => {
  class Element {
    children = [];
    append(el) { this.children.push(el); }
    replaceChildren() { this.children.length = 0; }
    set innerHTML(_) { throw Error('Unsafe rendering'); }
  }
  const table = new Element();
  const malicious = '<img src=x onerror=alert(1)>';
  drawRows(table, {createElement: () => new Element()}, [{name: malicious, phone: '+12025550148', email: 'fixture@example.test', createdAt: 'now'}]);
  assert.equal(table.children[0].children[0].textContent, malicious);
  assert.throws(() => drawRows(table, {}, Array(101).fill({})));
});
test('signed-out calls do not send a request; authenticated viewer uses GET only', async () => {
  const f = async () => { throw Error('Unexpected outbound request'); };
  await assert.rejects(loadContacts(AWS, '', f), /Sign in/);
  assert.deepEqual(await loadContacts(AWS, 'test-access', async (url, init) => {
    assert.equal(url, AWS.api + '/api/test-contacts');
    assert.equal(init.method, 'GET');
    assert.equal(init.credentials, 'omit');
    assert.equal(init.redirect, 'error');
    assert.equal(init.headers.Authorization, 'Bearer test-access');
    return {status: 200, ok: true, json: async () => ({contacts: []})};
  }), {contacts: []});
});
test('access denial and malformed upstream data are handled', async () => {
  for (const status of [401, 403]) assert.deepEqual(await loadContacts(AWS, 'fixture', async () => ({status})), {denied: true});
  await assert.rejects(loadContacts(AWS, 'fixture', async () => ({status: 500, ok: false})));
  await assert.rejects(loadContacts(AWS, 'fixture', async () => ({status: 200, ok: true, json: async () => ({contacts: 'invalid'})})));
});
test('PKCE challenge matches S256 and distinct random state', async () => {
  const a = await pkce(webcrypto), b = await pkce(webcrypto);
  assert.match(a.verifier, /^[A-Za-z0-9_-]{43}$/);
  assert.equal(a.challenge, createHash('sha256').update(a.verifier).digest('base64url'));
  assert.notEqual(a.state, a.verifier);
  assert.notEqual(a.state, b.state);
});
