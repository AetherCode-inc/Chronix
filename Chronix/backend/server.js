'use strict';

require('dotenv').config();

const crypto = require('node:crypto');
const express = require('express');
const session = require('express-session');
const MemoryStore = require('memorystore')(session);
const jwt = require('jsonwebtoken');
const passport = require('passport');
const SteamStrategy = require('passport-steam').Strategy;

const app = express();
const PORT = Number(process.env.PORT || 3000);
const BASE_URL = (process.env.BASE_URL || process.env.RENDER_EXTERNAL_URL || '').replace(/\/$/, '');
const JWT_SECRET = process.env.JWT_SECRET || '';
const SESSION_SECRET = process.env.SESSION_SECRET || '';
const REQUEST_TTL_MS = 5 * 60 * 1000;
const MAX_PENDING_REQUESTS = 10000;
const MAX_RATE_LIMIT_BUCKETS = 25000;
const pendingRequests = new Map();
const rateLimitBuckets = new Map();

let parsedBaseUrl;
try {
  parsedBaseUrl = new URL(BASE_URL);
} catch {
  parsedBaseUrl = null;
}

if (
  !parsedBaseUrl ||
  !['https:', 'http:'].includes(parsedBaseUrl.protocol) ||
  parsedBaseUrl.username ||
  parsedBaseUrl.password ||
  !JWT_SECRET ||
  !SESSION_SECRET ||
  Buffer.byteLength(JWT_SECRET, 'utf8') < 32 ||
  Buffer.byteLength(SESSION_SECRET, 'utf8') < 32 ||
  JWT_SECRET === SESSION_SECRET
) {
  console.error('Invalid configuration. Set a valid BASE_URL and two distinct random secrets of at least 32 bytes.');
  process.exit(1);
}

if (process.env.NODE_ENV === 'production' && parsedBaseUrl.protocol !== 'https:') {
  console.error('BASE_URL must use HTTPS in production.');
  process.exit(1);
}

app.disable('x-powered-by');
app.set('query parser', 'simple'); // This service only needs the single `rid` query value.
app.set('trust proxy', 1); // Render terminates TLS at one trusted reverse proxy.

// Conservative security headers. No auth response should be cached or embedded.
app.use((_req, res, next) => {
  res.setHeader('Cache-Control', 'no-store, private');
  res.setHeader('Pragma', 'no-cache');
  res.setHeader('X-Content-Type-Options', 'nosniff');
  res.setHeader('X-Frame-Options', 'DENY');
  res.setHeader('Referrer-Policy', 'no-referrer');
  res.setHeader('Permissions-Policy', 'camera=(), microphone=(), geolocation=()');
  res.setHeader('Cross-Origin-Opener-Policy', 'same-origin');
  res.setHeader('Cross-Origin-Resource-Policy', 'same-origin');
  res.setHeader('X-Permitted-Cross-Domain-Policies', 'none');
  res.setHeader('Content-Security-Policy', "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'");
  if (parsedBaseUrl.protocol === 'https:') {
    res.setHeader('Strict-Transport-Security', 'max-age=31536000; includeSubDomains');
  }
  next();
});

app.use(express.json({ limit: '8kb', strict: true }));
const sessionStore = new MemoryStore({
  checkPeriod: 60 * 1000,
  ttl: 10 * 60 * 1000,
  max: 5 * 1024 * 1024
});

app.use(session({
  name: parsedBaseUrl.protocol === 'https:' ? '__Host-chronix.sid' : 'chronix.sid',
  store: sessionStore,
  secret: SESSION_SECRET,
  resave: false,
  saveUninitialized: false,
  rolling: false,
  cookie: {
    httpOnly: true,
    sameSite: 'lax',
    secure: parsedBaseUrl.protocol === 'https:',
    path: '/',
    maxAge: 10 * 60 * 1000
  }
}));
app.use(passport.initialize());
app.use(passport.session());

function rateLimit({ scope, max, windowMs }) {
  return (req, res, next) => {
    const now = Date.now();
    const client = req.ip || req.socket.remoteAddress || 'unknown';
    const key = `${scope}:${client}`;
    if (rateLimitBuckets.size > 20000) {
      for (const [oldKey, oldBucket] of rateLimitBuckets.entries()) {
        if (oldBucket.resetAt <= now) rateLimitBuckets.delete(oldKey);
      }
    }
    let bucket = rateLimitBuckets.get(key);

    if (!bucket && rateLimitBuckets.size >= MAX_RATE_LIMIT_BUCKETS) {
      for (const [oldKey, oldBucket] of rateLimitBuckets.entries()) {
        if (oldBucket.resetAt <= now) rateLimitBuckets.delete(oldKey);
      }
      if (rateLimitBuckets.size >= MAX_RATE_LIMIT_BUCKETS) {
        return res.status(503).json({ error: 'Authentication service is temporarily busy.' });
      }
    }

    if (!bucket || bucket.resetAt <= now) {
      bucket = { count: 0, resetAt: now + windowMs };
      rateLimitBuckets.set(key, bucket);
    }

    bucket.count += 1;
    if (bucket.count > max) {
      res.setHeader('Retry-After', String(Math.max(1, Math.ceil((bucket.resetAt - now) / 1000))));
      return res.status(429).json({ error: 'Too many requests. Please try again later.' });
    }

    return next();
  };
}

function isValidRequestId(value) {
  return typeof value === 'string' && /^[a-f0-9]{64}$/.test(value);
}

function hasValidPollKey(req, record) {
  const provided = req.get('x-chronix-poll-key') || '';
  if (!provided || !/^[a-f0-9]{64}$/.test(provided)) return false;
  const suppliedHash = crypto.createHash('sha256').update(provided, 'utf8').digest();
  return Buffer.isBuffer(record.pollKeyHash) &&
    record.pollKeyHash.length === suppliedHash.length &&
    crypto.timingSafeEqual(record.pollKeyHash, suppliedHash);
}

passport.serializeUser((user, done) => done(null, user.steamId));
passport.deserializeUser((steamId, done) => done(null, { steamId }));

passport.use(new SteamStrategy({
  returnURL: `${BASE_URL}/auth/steam/return`,
  realm: `${BASE_URL}/`,
  // OpenID verification provides the SteamID64. No Steam Web API key or profile access is needed.
  profile: false
}, (identifier, _profile, done) => {
  const match = String(identifier).match(/\/id\/(\d+)$/);
  if (!match) return done(new Error('SteamID64 was not present in the OpenID identifier.'));
  return done(null, { steamId: match[1] });
}));

app.get('/health', (_req, res) => res.json({ status: 'ok', service: 'chronix-auth' }));

app.post('/api/auth/start', rateLimit({ scope: 'auth-start', max: 10, windowMs: 15 * 60 * 1000 }), (_req, res) => {
  if (pendingRequests.size >= MAX_PENDING_REQUESTS) {
    return res.status(503).json({ error: 'Authentication service is busy. Please try again shortly.' });
  }

  const requestId = crypto.randomBytes(32).toString('hex');
  const pollKey = crypto.randomBytes(32).toString('hex');
  const pollKeyHash = crypto.createHash('sha256').update(pollKey, 'utf8').digest();
  pendingRequests.set(requestId, {
    status: 'pending',
    pollKeyHash,
    createdAt: Date.now(),
    expiresAt: Date.now() + REQUEST_TTL_MS
  });

  return res.json({
    requestId,
    pollKey,
    authUrl: `${BASE_URL}/auth/steam?rid=${encodeURIComponent(requestId)}`
  });
});

app.get('/auth/steam', rateLimit({ scope: 'steam-openid-start', max: 30, windowMs: 15 * 60 * 1000 }), (req, res, next) => {
  const requestId = String(req.query.rid || '');
  const record = pendingRequests.get(requestId);
  if (!isValidRequestId(requestId) || !record || record.expiresAt < Date.now()) {
    return res.status(400).send('This Chronix sign-in request has expired. Return to the app and try again.');
  }

  req.session.regenerate((regenerateError) => {
    if (regenerateError) return next(regenerateError);
    req.session.chronixRequestId = requestId;
    req.session.save((saveError) => {
      if (saveError) return next(saveError);
      passport.authenticate('steam')(req, res, next);
    });
  });
});

app.get('/auth/steam/return',
  rateLimit({ scope: 'steam-openid-return', max: 60, windowMs: 15 * 60 * 1000 }),
  passport.authenticate('steam', { failureRedirect: '/auth/failed' }),
  (req, res) => {
    const requestId = req.session.chronixRequestId;
    const record = pendingRequests.get(requestId);
    if (!record || record.expiresAt < Date.now()) {
      return res.status(410).send('Chronix sign-in request expired. Return to the app and try again.');
    }

    record.status = 'authorized';
    record.steamId = req.user.steamId;
    req.session.destroy((destroyError) => {
      if (destroyError) return res.status(500).send('Chronix could not finish sign-in. Return to the app and try again.');
      res.clearCookie(parsedBaseUrl.protocol === 'https:' ? '__Host-chronix.sid' : 'chronix.sid', {
        httpOnly: true,
        sameSite: 'lax',
        secure: parsedBaseUrl.protocol === 'https:',
        path: '/',
      });
      res.type('html').send(`<!doctype html>
      <html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
      <title>Chronix — signed in</title>
      <body style="font:16px system-ui;background:#0b0d16;color:#f5f2ff;display:grid;place-items:center;min-height:90vh">
        <main style="max-width:440px;padding:32px;text-align:center;background:#171b2b;border-radius:20px">
          <h1>Chronix connected</h1><p>Steam confirmed your account. Return to the Chronix app to finish signing in.</p>
        </main>
      </body></html>`);
    });
  }
);

app.get('/auth/failed', rateLimit({ scope: 'steam-openid-failed', max: 60, windowMs: 15 * 60 * 1000 }), (req, res) => {
  const requestId = req.session.chronixRequestId;
  const record = pendingRequests.get(requestId);
  if (record) record.status = 'failed';
  if (!req.session) return res.status(401).send('Steam sign-in was not completed. Return to Chronix and try again.');
  req.session.destroy(() => {
    res.clearCookie(parsedBaseUrl.protocol === 'https:' ? '__Host-chronix.sid' : 'chronix.sid', {
      httpOnly: true,
      sameSite: 'lax',
      secure: parsedBaseUrl.protocol === 'https:',
      path: '/',
    });
    res.status(401).send('Steam sign-in was not completed. Return to Chronix and try again.');
  });
});

app.get('/api/auth/poll/:requestId', rateLimit({ scope: 'auth-poll', max: 600, windowMs: 5 * 60 * 1000 }), (req, res) => {
  const requestId = String(req.params.requestId || '');
  const record = pendingRequests.get(requestId);
  if (!isValidRequestId(requestId) || !record || record.expiresAt < Date.now()) {
    pendingRequests.delete(requestId);
    return res.status(404).json({ error: 'Sign-in request expired.' });
  }

  // requestId appears in the browser redirect URL. It is not sufficient to poll
  // for the Chronix JWT: only the app also knows the one-time poll key.
  if (!hasValidPollKey(req, record)) {
    return res.status(403).json({ error: 'Invalid authentication polling key.' });
  }

  if (record.status === 'pending') return res.json({ status: 'pending' });
  if (record.status === 'failed') {
    pendingRequests.delete(requestId);
    return res.json({ status: 'failed' });
  }

  const token = jwt.sign(
    { sub: record.steamId, iss: 'chronix-auth' },
    JWT_SECRET,
    { expiresIn: '30d' }
  );
  pendingRequests.delete(requestId);
  return res.json({ status: 'authorized', steamId: record.steamId, token });
});

// Expire abandoned login requests and old rate-limit buckets.
setInterval(() => {
  const now = Date.now();
  for (const [requestId, record] of pendingRequests.entries()) {
    if (record.expiresAt <= now) pendingRequests.delete(requestId);
  }
  for (const [key, bucket] of rateLimitBuckets.entries()) {
    if (bucket.resetAt <= now) rateLimitBuckets.delete(key);
  }
}, 60_000).unref();

app.use((error, _req, res, _next) => {
  // Do not dump request/session objects or raw errors into production logs.
  console.error('Chronix auth error:', error && error.name ? error.name : 'UnknownError');
  res.status(500).json({ error: 'Internal authentication error.' });
});

app.listen(PORT, '0.0.0.0', () => {
  console.log(`Chronix auth listening on port ${PORT}`);
});
