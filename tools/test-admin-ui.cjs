#!/usr/bin/env node
// Exercise the actual dashboard script without a server, browser or dependencies.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const dashboard = fs.readFileSync(path.join(__dirname, '../server/admin-ui/src/dashboard.js'), 'utf8');
const script = dashboard
  .replace(/^import .* from 'vue';$/m, 'const { ref, computed, onMounted } = Vue;')
  .replace('export function', 'function') + '\napp = setupDashboard();';
let app, response = {ok: false, status: 500}, copySucceeds = false, removed = 0;
let performFetch = async () => response;
let confirmDismissal = false;
const context = {
  Vue: {
    ref: value => ({value}),
    computed: callback => ({get value() { return callback(); }}),
    onMounted: () => {},
  },
  fetch: (...args) => performFetch(...args),
  confirm: () => confirmDismissal,
  setTimeout: () => 0,
  navigator: {},
  document: {
    createElement: () => ({style: {}, select() {}, remove() { removed++; }}),
    body: {appendChild() {}},
    execCommand: () => copySucceeds,
  },
};
vm.runInNewContext(script, context, {filename: 'dashboard.js'});
app = context.app;
const lastToast = () => app.toasts.value.at(-1);
(async () => {
  app.authenticated.value = true;
  await app.loadAccounts();
  assert.equal(lastToast().type, 'danger');
  assert.equal(app.loading.value, false);
  await app.logout();
  assert.equal(app.authenticated.value, true, 'A failed logout must not claim success');
  assert.equal(lastToast().type, 'danger');
  response = {ok: true, status: 200};
  await app.logout();
  assert.equal(app.authenticated.value, false);
  app.copyText('example');
  assert.equal(lastToast().type, 'danger', 'A failed copy must not claim success');
  assert.equal(removed, 1);
  copySucceeds = true;
  app.copyText('example');
  assert.equal(lastToast().type, 'success');
  assert.equal(removed, 2);

  app.authenticated.value = true;
  let deviceRequests = 0;
  performFetch = async url => {
    if (url.endsWith('/devices')) {
      deviceRequests++;
      return {ok: true, status: 200, json: async () => ({token: 'test-only-token'})};
    }
    return {ok: true, status: 200, json: async () => []};
  };
  await Promise.all([app.addDevice('account'), app.addDevice('account')]);
  assert.equal(deviceRequests, 1);
  app.closeCreatedDevice();
  assert.equal(app.createdDevice.value.token, 'test-only-token');
  confirmDismissal = true;
  app.closeCreatedDevice();
  assert.equal(app.createdDevice.value, null);

  app.showPasswordModal.value = true;
  app.pwdForm.value = {current: 'previous', new: 'sample new password', repeat: 'sample new password'};
  performFetch = async url => url.endsWith('/me')
    ? {ok: true, status: 200, json: async () => ({authenticated: true})}
    : {ok: false, status: 401};
  await app.changePassword();
  assert.equal(app.authenticated.value, true);
  assert.match(app.pwdError.value, /current password is incorrect/);
  performFetch = async url => url.endsWith('/me')
    ? {ok: true, status: 200, json: async () => ({authenticated: false})}
    : {ok: false, status: 401};
  await app.changePassword();
  assert.equal(app.authenticated.value, false);
  assert.equal(app.showPasswordModal.value, false);
  assert.match(app.loginError.value, /session expired/);
  console.log('PASS: dashboard, one-time tokens, session expiry and clipboard handling');
})().catch(error => { console.error(error); process.exitCode = 1; });
