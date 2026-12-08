/**
 * Prints a zbugs JWT for a user, signed with `AUTH_SECRET` from `.env` as
 * the API server signs its login tokens, for a client that can't log in
 * through GitHub in development, such as the Swift app (apps/zbugs-swift).
 *
 *   pnpm dev-token <userID> [crew|user]
 */
import '../../../packages/shared/src/dotenv.ts';

import {signLoginToken} from '../server/login-token.ts';

const [sub, role = 'user'] = process.argv.slice(2);
if (!sub || (role !== 'crew' && role !== 'user')) {
  process.stderr.write('Usage: pnpm dev-token <userID> [crew|user]\n');
  process.exit(2);
}
const jwt = await signLoginToken({
  sub,
  role,
  name: sub,
  iat: Math.floor(Date.now() / 1000),
  exp: 0, // signLoginToken sets it
});
process.stdout.write(jwt + '\n');
