// A token of the device sign-in from a TEST MatPhoto, for the screenshots and the walk through the app:
//   node scripts/test-token.mjs http://<test-matphoto>:<port> [--setup /storage/sample]
// Signs in with the test account admin@example.com / Start12345 (registers it on a fresh MatPhoto: the first account is the administrator),
// with --setup adds the folder as a library and scans it, then starts a device sign-in, allows it in the web like a person and prints the token.
// Only for test servers: it types the password of the test account.
const [base, flag, folder] = process.argv.slice(2);
if (!base) {
  console.error('usage: node scripts/test-token.mjs <MatPhoto> [--setup <folder>]');
  process.exit(2);
}

const email = process.env.MATPHOTO_TEST_EMAIL ?? 'admin@example.com';
const password = process.env.MATPHOTO_TEST_PASSWORD ?? 'Start12345';
const cookies = new Map();

async function request(path, options = {}) {
  const headers = { ...(options.headers ?? {}), cookie: [...cookies].map(([k, v]) => `${k}=${v}`).join('; ') };
  const response = await fetch(base + path, { ...options, headers, redirect: 'manual' });
  for (const line of response.headers.getSetCookie?.() ?? []) {
    const [pair] = line.split(';');
    const index = pair.indexOf('=');
    cookies.set(pair.slice(0, index), pair.slice(index + 1));
  }
  return response;
}

/** GET a page, then POST its form (with its antiforgery token) with the fields. */
async function submit(path, fields, handler) {
  let page = await request(path);
  // a fresh MatPhoto sends the sign-in to the registration of its first account
  for (let hops = 0; hops < 3 && page.status >= 300 && page.status < 400 && page.headers.get('location'); hops++) {
    path = new URL(page.headers.get('location'), base).pathname + new URL(page.headers.get('location'), base).search;
    page = await request(path);
  }
  const html = await page.text();
  const token = html.match(/name="__RequestVerificationToken"[^>]*value="([^"]+)"/)?.[1];
  if (!token) {
    throw new Error(`no form on ${path} (${page.status})`);
  }
  const body = new URLSearchParams({ ...fields, __RequestVerificationToken: token });
  const target = handler ? `${path}${path.includes('?') ? '&' : '?'}handler=${handler}` : path;
  return request(target, { method: 'POST', body, headers: { 'content-type': 'application/x-www-form-urlencoded' } });
}

const signedIn = async () => (await request('/Account')).status === 200;

let login = await submit('/Account/Login', { Email: email, Password: password, Remember: 'true' });
if (!(await signedIn())) {
  await submit('/Account/Register', { DisplayName: 'Admin', Email: email, Password: password, TimeZone: 'Europe/Berlin' });
  if (!(await signedIn())) {
    login = await submit('/Account/Login', { Email: email, Password: password, Remember: 'true' });
  }
}
if (!(await signedIn())) {
  throw new Error(`cannot sign in as ${email} (${login.status})`);
}

if (flag === '--setup' && folder) {
  const libraries = await (await request('/Admin/Storages')).text();
  if (!libraries.includes(folder)) {
    const saved = await submit('/Admin/Storages/Edit', {
      Name: 'Beispiele', Kind: 'Local', RootPath: folder, IsActive: 'true', IsLibrary: 'true', ScanIntervalMinutes: '60',
    });
    console.error(`library ${folder}: ${saved.status} ${saved.headers.get('location') ?? ''}`);
  }
}

const start = await (await request('/api/apps/v1/device/start', {
  method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ client: 'matphoto-ios', deviceName: 'MatPhoto-Test (Simulator)' }),
})).json();
const allowed = await submit(`/Account/Apps/Link?code=${encodeURIComponent(start.userCode)}`, { Code: start.userCode }, 'Allow');
if (allowed.status >= 400) {
  throw new Error(`allowing the device failed (${allowed.status})`);
}

const poll = await request('/api/apps/v1/device/poll', {
  method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ deviceCode: start.deviceCode }),
});
if (poll.status !== 200) {
  throw new Error(`no token (${poll.status}: ${await poll.text()})`);
}
const { token } = await poll.json();
console.log(token);
