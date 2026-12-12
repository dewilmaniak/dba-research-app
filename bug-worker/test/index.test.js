// node --test bug-worker/test
import assert from 'node:assert/strict';
import {test} from 'node:test';

import worker, {body, check, file} from '../src/index.js';

const png = 'iVBORw0KGgoAAAANSUhEUg==';
const env = {REPO: 'me/bugs', GITHUB_TOKEN: 'secret', BRANCH: 'main'};

test('check refuses empty, oversized and non-PNG reports', () => {
  assert.equal(check({title: 'Grey screen'}), null);
  assert.equal(check({description: 'x'}), null);
  assert.match(check({}), /what went wrong/);
  assert.match(check({title: 'x'.repeat(201)}), /large/);
  assert.match(check({title: 't', screenshot: 'aGVsbG8='}), /PNG/);
  assert.match(check({title: 't', errors: 'boom'}), /list/);
  assert.match(check({title: 't', screenshot: png + 'A'.repeat(4_000_000)}), /large/);
});

test('file commits the screenshot to the private repo, then opens the issue with it', async () => {
  const calls = [];
  const fetcher = async (url, init) => {
    calls.push({url, method: init.method, body: JSON.parse(init.body), auth: init.headers.authorization});
    return new Response(JSON.stringify(url.endsWith('/issues') ? {number: 7} : {}), {status: 201});
  };
  const n = await file({title: 'Grey screen', description: 'While reading', screenshot: png, errors: ['E']}, env, 'abc', fetcher);
  assert.equal(n, 7);
  assert.equal(calls.length, 2);
  assert.match(calls[0].url, /^https:\/\/api\.github\.com\/repos\/me\/bugs\/contents\/screenshots\/\d{4}-\d\d\/abc\.png$/);
  assert.equal(calls[0].method, 'PUT');
  assert.equal(calls[0].body.content, png);
  assert.equal(calls[0].auth, 'Bearer secret');
  assert.equal(calls[1].url, 'https://api.github.com/repos/me/bugs/issues');
  assert.equal(calls[1].body.title, 'Grey screen');
  assert.match(calls[1].body.body, /!\[screenshot\]\(https:\/\/github\.com\/me\/bugs\/blob\/main\/screenshots\/.*abc\.png\?raw=true\)/);
  assert.match(calls[1].body.body, /```\nE\n```/);
});

test('without a screenshot only the issue is made; a title comes from the text', async () => {
  const calls = [];
  const fetcher = async (url, init) => {
    calls.push(JSON.parse(init.body));
    return new Response('{"number":3}', {status: 201});
  };
  assert.equal(await file({description: 'It froze\nafter a while'}, env, 'x', fetcher), 3);
  assert.equal(calls.length, 1);
  assert.equal(calls[0].title, 'It froze');
});

test('a GitHub failure is an error, not a silent success', async () => {
  const fetcher = async () => new Response('Bad credentials', {status: 401});
  await assert.rejects(file({title: 't'}, env, 'x', fetcher), /401/);
});

test('the environment cannot inject HTML', () => {
  assert.doesNotMatch(body({environment: '<img src=x onerror=alert(1)>'}, null), /<img/);
});

test('the worker refuses unknown clients and wrong methods before anything else', async () => {
  const post = (headers) => new Request('https://w/report', {method: 'POST', headers, body: '{}'});
  assert.equal((await worker.fetch(post({}), env)).status, 403);
  assert.equal((await worker.fetch(new Request('https://w/report'), env)).status, 405);
  assert.equal((await worker.fetch(new Request('https://w/other'), env)).status, 404);
  const limited = {...env, LIMITER: {limit: async () => ({success: false})}};
  assert.equal((await worker.fetch(post({'x-app': 'dba-companion'}), limited)).status, 429);
  assert.equal((await worker.fetch(post({'x-app': 'dba-companion'}), env)).status, 400);
});
