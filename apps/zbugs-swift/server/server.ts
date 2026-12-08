/**
 * Runs zbugs' backend for the Swift app, in development and in the
 * end-to-end tests: a fresh Postgres database with zbugs' migrations and
 * seed data, zbugs' API server (apps/zbugs/api), and zero-cache, all from
 * this repository's sources. With `ZBUGS_KEEP=1` it keeps the database, the
 * replica, and its signing secret from the last run instead, so an app keeps
 * its local data and its token across restarts, it waits for Postgres to
 * answer before it starts, and it outlives zero-cache: when zero-cache
 * exits, as when Postgres is unreachable after this machine sleeps, it
 * restarts zero-cache once Postgres answers again. With `ZBUGS_PG_START` it
 * also starts Postgres when Postgres is stopped, at startup or later.
 *
 *   node apps/zbugs-swift/server/server.ts
 *
 * Needs Node 24 and `psql` on the PATH, and Postgres with
 * `wal_level = logical`. Prints a token for the seeded crew user, then
 * `ready <zero-cache URL> <API URL>` once both serve, and stops everything
 * on SIGINT or SIGTERM.
 *
 * Environment:
 *   ZBUGS_PG         admin connection URL
 *                    (default postgresql://postgres@127.0.0.1:5432/postgres)
 *   ZBUGS_DB         database to (re)create (default zbugs_swift)
 *   ZBUGS_SEED       seed data directory in apps/zbugs/db/seed-data
 *                    (default github)
 *   ZBUGS_HOST       interface to listen on (default 127.0.0.1); 0.0.0.0
 *                    serves the network too, for an app on a device
 *   ZBUGS_PORT       zero-cache port (default 4848)
 *   ZBUGS_API_PORT   API server port (default 5173)
 *   ZBUGS_DIR        working directory for the replica (default a temp dir)
 *   ZBUGS_KEEP       1 to keep the last run's database, and the replica and
 *                    secrets in ZBUGS_DIR, which it needs, to wait for Postgres
 *                    at startup, and to restart zero-cache when it exits
 *   ZBUGS_PG_START   with ZBUGS_KEEP, a shell command that starts Postgres,
 *                    run once Postgres has refused three checks 10 seconds
 *                    apart, at startup or later (for example `docker compose
 *                    -f apps/zbugs/docker/docker-compose.yml start`)
 */
import {execFileSync, spawn} from 'node:child_process';
import {randomBytes} from 'node:crypto';
import {
  existsSync,
  mkdtempSync,
  readFileSync,
  readdirSync,
  rmSync,
  writeFileSync,
} from 'node:fs';
import {registerHooks} from 'node:module';
import {networkInterfaces, tmpdir} from 'node:os';
import {join} from 'node:path';
import {fileURLToPath, pathToFileURL} from 'node:url';
import {postgresAnswers, waitForPostgres, watchPostgres} from './postgres.ts';

const env = process.env;
const adminURL =
  env['ZBUGS_PG'] ?? 'postgresql://postgres@127.0.0.1:5432/postgres';
const dbName = env['ZBUGS_DB'] ?? 'zbugs_swift';
const host = env['ZBUGS_HOST'] ?? '127.0.0.1';
const everywhere = host === '0.0.0.0';
/** Where this script reaches the servers. */
const localHost = everywhere ? '127.0.0.1' : host;
const port = Number(env['ZBUGS_PORT'] ?? 4848);
const apiPort = Number(env['ZBUGS_API_PORT'] ?? 5173);
const workDir = env['ZBUGS_DIR'] ?? mkdtempSync(join(tmpdir(), 'zbugs-swift-'));
const keep = env['ZBUGS_KEEP'] === '1';
if (keep && !env['ZBUGS_DIR']) {
  process.stderr.write(
    'ZBUGS_KEEP needs ZBUGS_DIR, for the replica and keys\n',
  );
  process.exit(2);
}

const here = (path: string) => fileURLToPath(new URL(path, import.meta.url));
const zbugs = here('../../zbugs/');
const upstreamURL = (() => {
  const url = new URL(adminURL);
  url.pathname = `/${dbName}`;
  return url.toString();
})();

/**
 * The API URLs zero-cache may forward to: clients send the URL they know
 * the API server by. On this machine that can be either loopback name; on a
 * device, any of this machine's network addresses.
 */
function apiURLs(path: string) {
  const hosts =
    localHost === '127.0.0.1' || localHost === 'localhost'
      ? ['127.0.0.1', 'localhost']
      : [localHost];
  if (everywhere) {
    for (const address of Object.values(networkInterfaces()).flat()) {
      if (address?.family === 'IPv4' && !address.internal) {
        hosts.push(address.address);
      }
    }
  }
  return hosts.map(h => `http://${h}:${apiPort}/api/${path}`).join(',');
}

function psql(url: string, ...args: string[]) {
  execFileSync('psql', [url, '-v', 'ON_ERROR_STOP=1', '-q', ...args], {
    stdio: ['ignore', 'ignore', 'inherit'],
  });
}

// A kept backend can start while this machine sleeps, when Postgres in
// Docker's VM doesn't answer until the VM wakes, so it waits for Postgres.
if (keep) {
  await waitForPostgres(adminURL, env, env['ZBUGS_PG_START']);
}

// The database: zbugs' migrations, then its seed script. Kept, it also
// holds zero-cache's client groups, which an app's local data belongs to.
const kept =
  keep &&
  execFileSync(
    'psql',
    [adminURL, '-tAc', `SELECT 1 FROM pg_database WHERE datname = '${dbName}'`],
    {encoding: 'utf8'},
  ).trim() === '1';
if (!kept) {
  psql(adminURL, '-c', `DROP DATABASE IF EXISTS ${dbName} WITH (FORCE)`);
  psql(adminURL, '-c', `CREATE DATABASE ${dbName}`);
  const migrations = join(zbugs, 'db/migrations');
  for (const file of readdirSync(migrations)
    .filter(f => f.endsWith('.sql'))
    .sort()) {
    // In a transaction each, as drizzle-kit applies them.
    psql(upstreamURL, '--single-transaction', '-f', join(migrations, file));
  }
  execFileSync(process.execPath, [join(zbugs, 'scripts/seed.ts')], {
    cwd: zbugs,
    stdio: ['ignore', 'ignore', 'inherit'],
    env: {
      ...env,
      ['ZERO_UPSTREAM_DB']: upstreamURL,
      ['ZERO_SEED_DATA_DIR']: join(
        zbugs,
        'db/seed-data',
        env['ZBUGS_SEED'] ?? 'github',
      ),
    },
  });
  // A replica of an earlier database.
  for (const file of readdirSync(workDir)) {
    if (file.startsWith('replica.db')) rmSync(join(workDir, file));
  }
}
const crewID = execFileSync(
  'psql',
  [
    upstreamURL,
    '-tAc',
    `SELECT id FROM "user" WHERE role = 'crew' ORDER BY login LIMIT 1`,
  ],
  {encoding: 'utf8'},
).trim();

// The API server, as `pnpm dev` runs it in apps/zbugs, with secrets of its
// own: the last run's, kept, so that the tokens it printed still work.
// `AUTH_SECRET` signs and verifies login tokens; `PRIVATE_JWK` only keys the
// unsubscribe links in notification emails, and any random string works.
const secretsFile = join(workDir, 'secrets.json');
type Secrets = {authSecret: string; unsubscribeSecret: string};
const {authSecret, unsubscribeSecret}: Secrets =
  keep && existsSync(secretsFile)
    ? (JSON.parse(readFileSync(secretsFile, 'utf8')) as Secrets)
    : {
        authSecret: randomBytes(32).toString('base64'),
        unsubscribeSecret: randomBytes(32).toString('base64'),
      };
if (keep) {
  writeFileSync(secretsFile, JSON.stringify({authSecret, unsubscribeSecret}));
}
env['ZERO_UPSTREAM_DB'] = upstreamURL;
env['AUTH_SECRET'] = authSecret;
env['PRIVATE_JWK'] = unsubscribeSecret;
const zeroSources: Record<string, string> = {
  '@rocicorp/zero': 'zero.ts',
  '@rocicorp/zero/server': 'server.ts',
  '@rocicorp/zero/server/adapters/postgresjs': 'adapters/postgresjs.ts',
};
// What Vite does for apps/zbugs: `@rocicorp/zero` is its sources, and a
// relative `.js` import may name a `.ts` file.
registerHooks({
  resolve(specifier, context, next) {
    const source = zeroSources[specifier];
    if (source) {
      return {
        url: pathToFileURL(here(`../../../packages/zero/src/${source}`)).href,
        shortCircuit: true,
      };
    }
    try {
      return next(specifier, context);
    } catch (e) {
      if (specifier.startsWith('.') && specifier.endsWith('.js')) {
        return next(specifier.slice(0, -3) + '.ts', context);
      }
      throw e;
    }
  },
});
const {fastify} = (await import('../../zbugs/api/index.ts')) as {
  fastify: {
    listen(o: {port: number; host: string}): Promise<string>;
    close(): Promise<void>;
  };
};
await fastify.listen({port: apiPort, host});

function startZeroCache() {
  const child = spawn(
    process.execPath,
    [here('../../../packages/zero-cache/src/server/runner/main.ts')],
    {
      stdio: ['ignore', 'inherit', 'inherit'],
      env: {
        ...env,
        ['NODE_ENV']: 'development',
        ['ZERO_UPSTREAM_DB']: upstreamURL,
        ['ZERO_REPLICA_FILE']: join(workDir, 'replica.db'),
        ['ZERO_PORT']: String(port),
        ['ZERO_QUERY_URL']: apiURLs('query'),
        ['ZERO_MUTATE_URL']: apiURLs('mutate'),
        ['ZERO_NUM_SYNC_WORKERS']: '1',
        // zbugs' API returns the userID it validated from /query and
        // /mutate, so refuse a connection's userID it didn't vouch for.
        ['ZERO_AUTH_REQUIRE_SERVER_USER_ID']: 'true',
        ['ZERO_LOG_LEVEL']: env['ZERO_LOG_LEVEL'] ?? 'info',
      },
    },
  );
  child.on('exit', code => void restartZeroCache(code));
  return child;
}

/**
 * zero-cache exits when it loses Postgres, as when this machine sleeps and
 * Docker's VM wakes after it, and leaves restarting it to a supervisor. A
 * kept backend is long-lived, so it restarts zero-cache once Postgres
 * answers again; otherwise, as in the tests, it stops.
 */
async function restartZeroCache(code: number | null) {
  process.stderr.write(`zero-cache exited with ${code}\n`);
  if (!keep || !ready) {
    stop(1);
  }
  do {
    await new Promise(resolve => setTimeout(resolve, 5000));
  } while (!(await postgresAnswers(upstreamURL, env)));
  process.stderr.write('restarting zero-cache\n');
  zeroCache = startZeroCache();
}

let ready = false;
let zeroCache = startZeroCache();

function stop(code: number): never {
  zeroCache.kill('SIGTERM');
  void fastify.close();
  process.exit(code);
}
process.on('SIGINT', () => stop(0));
process.on('SIGTERM', () => stop(0));

for (let i = 0; ; i++) {
  try {
    const res = await fetch(`http://${localHost}:${port}/`);
    if (res.ok) {
      break;
    }
  } catch {
    // Not listening yet.
  }
  if (i > 600) {
    process.stderr.write('zero-cache did not start\n');
    stop(1);
  }
  await new Promise(resolve => setTimeout(resolve, 100));
}

// The token a client logs in with: the crew user's, as `pnpm dev-token`
// mints it. It is signed here, not by running that script, because zbugs'
// login-token module loads `@rocicorp/zero`, which only the hooks above
// resolve to its sources.
const {signLoginToken} =
  (await import('../../zbugs/server/login-token.ts')) as {
    signLoginToken(payload: {
      sub: string;
      role: 'crew';
      name: string;
      iat: number;
      exp: number;
    }): Promise<string>;
  };
const token = await signLoginToken({
  sub: crewID,
  role: 'crew',
  name: crewID,
  iat: Math.floor(Date.now() / 1000),
  exp: 0, // signLoginToken sets it
});
process.stdout.write(`token ${token}\n`);
ready = true;
process.stdout.write(
  `ready ws://${localHost}:${port} http://${localHost}:${apiPort}\n`,
);
if (keep && env['ZBUGS_PG_START']) {
  watchPostgres(upstreamURL, env, env['ZBUGS_PG_START']);
}
