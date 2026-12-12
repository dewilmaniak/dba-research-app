// Takes bug reports from the DBA Companion app and files them as issues in a private GitHub repo.
//
// The GitHub token lives only here, as a Cloudflare secret (GITHUB_TOKEN): the app holds none, and
// its users need no GitHub account. The token should be fine-grained, for the bug repo only, with
// "Issues" and "Contents" read and write. Screenshots are committed to that private repo and shown
// in the issue, so only the repo's owner sees them.
//
// POST /report  JSON {title, description, environment, errors: [string], screenshot: base64 PNG?}
//   → 201 {ok: true, number}  ·  400 bad report  ·  413 too large  ·  429 too many  ·  502 GitHub failed

const MAX_TEXT = 10_000;
const MAX_TITLE = 200;
const MAX_SCREENSHOT = 4_000_000; // base64 characters, about 3 MB of PNG
const PNG_BASE64 = 'iVBORw0KGgo'; // the start of every PNG

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (url.pathname === '/health') return json({ok: true});
    if (url.pathname !== '/report') return json({error: 'not found'}, 404);
    if (request.method !== 'POST') return json({error: 'POST a report'}, 405);
    // not a secret (anyone can read it out of the app): keeps out stray scanners
    if (request.headers.get('x-app') !== 'dba-companion') return json({error: 'unknown client'}, 403);

    if (env.LIMITER) {
      const who = request.headers.get('cf-connecting-ip') ?? 'unknown';
      const {success} = await env.LIMITER.limit({key: who});
      if (!success) return json({error: 'Too many reports. Please try again later.'}, 429);
    }

    const size = Number(request.headers.get('content-length') ?? 0);
    if (size > MAX_SCREENSHOT + 3 * MAX_TEXT) return json({error: 'report too large'}, 413);
    let report;
    try {
      report = await request.json();
    } catch {
      return json({error: 'not JSON'}, 400);
    }
    const problem = check(report);
    if (problem) return json({error: problem}, problem.includes('large') ? 413 : 400);

    try {
      const number = await file(report, env, crypto.randomUUID());
      return json({ok: true, number}, 201);
    } catch (e) {
      console.log('GitHub failed:', e.message);
      return json({error: 'Could not file the report.'}, 502);
    }
  },
};

/** What is wrong with a report, or null. */
export function check(r) {
  if (!r || typeof r !== 'object') return 'no report';
  for (const k of ['title', 'description', 'environment']) {
    if (r[k] != null && typeof r[k] !== 'string') return `${k} must be text`;
  }
  if (!(r.title ?? '').trim() && !(r.description ?? '').trim()) return 'say what went wrong';
  if ((r.title ?? '').length > MAX_TITLE || (r.description ?? '').length > MAX_TEXT) return 'text too large';
  if ((r.environment ?? '').length > 1000) return 'environment too large';
  if (r.errors != null && (!Array.isArray(r.errors) || r.errors.some((e) => typeof e !== 'string'))) {
    return 'errors must be a list of text';
  }
  if ((r.errors ?? []).join('').length > MAX_TEXT) return 'errors too large';
  if (r.screenshot != null) {
    if (typeof r.screenshot !== 'string' || !r.screenshot.startsWith(PNG_BASE64)) return 'screenshot must be a PNG';
    if (r.screenshot.length > MAX_SCREENSHOT) return 'screenshot too large';
  }
  return null;
}

/** Files the report: the screenshot into the repo, then the issue. Returns the issue's number. */
export async function file(r, env, id, fetcher = fetch) {
  const repo = env.REPO;
  const branch = env.BRANCH ?? 'main';
  const gh = (path, method, body) =>
    fetcher(`https://api.github.com/repos/${repo}${path}`, {
      method,
      headers: {
        authorization: `Bearer ${env.GITHUB_TOKEN}`,
        accept: 'application/vnd.github+json',
        'x-github-api-version': '2022-11-28',
        'user-agent': 'dba-companion-bug-worker',
        'content-type': 'application/json',
      },
      body: JSON.stringify(body),
    }).then(async (res) => {
      if (!res.ok) throw new Error(`${method} ${path}: ${res.status} ${(await res.text()).slice(0, 200)}`);
      return res.json();
    });

  let picture = null;
  if (r.screenshot) {
    const month = new Date().toISOString().slice(0, 7);
    const path = `screenshots/${month}/${id}.png`;
    await gh(`/contents/${path}`, 'PUT', {message: `Screenshot for a bug report`, content: r.screenshot, branch});
    picture = `https://github.com/${repo}/blob/${branch}/${path}?raw=true`;
  }
  const issue = await gh('/issues', 'POST', {
    title: (r.title ?? '').trim() || firstLine(r.description),
    body: body(r, picture),
    labels: ['bug', 'from app'],
  });
  return issue.number;
}

export function body(r, picture) {
  const parts = ['**What happened**', (r.description ?? '').trim() || '_(no description)_', ''];
  if (picture) parts.push('**Screenshot**', `![screenshot](${picture})`, '');
  if (r.errors?.length) parts.push('**Recent errors**', '```', ...r.errors, '```', '');
  parts.push('---', `<sub>${clean(r.environment ?? '')} · sent from the app</sub>`);
  return parts.join('\n');
}

function firstLine(text) {
  const line = (text ?? '').trim().split('\n')[0];
  return line.length > 80 ? `${line.slice(0, 77)}…` : line || 'Bug report';
}

// the environment line goes into HTML: no tags
const clean = (s) => s.replace(/[<>]/g, '');

const json = (data, status = 200) =>
  new Response(JSON.stringify(data), {status, headers: {'content-type': 'application/json'}});
