'use strict';

require('dotenv').config();

const crypto = require('node:crypto');
const express = require('express');
const session = require('express-session');
const jwt = require('jsonwebtoken');
const passport = require('passport');
const SteamStrategy = require('passport-steam').Strategy;

const app = express();
const PORT = Number(process.env.PORT || 3000);
const BASE_URL = (process.env.BASE_URL || process.env.RENDER_EXTERNAL_URL || '').replace(/\/$/, '');
const JWT_SECRET = process.env.JWT_SECRET;
const SESSION_SECRET = process.env.SESSION_SECRET || JWT_SECRET;
const REQUEST_TTL_MS = 5 * 60 * 1000;
const pendingRequests = new Map();

if (!BASE_URL || !JWT_SECRET || !SESSION_SECRET) {
  console.error('Missing configuration. Set BASE_URL (or use Render), JWT_SECRET and SESSION_SECRET.');
  process.exit(1);
}

if (process.env.NODE_ENV === 'production' && !BASE_URL.startsWith('https://')) {
  console.error('BASE_URL must use HTTPS in production.');
  process.exit(1);
}

app.set('trust proxy', 1);
app.use(express.json({ limit: '16kb' }));
app.use(session({
  name: 'chronix.sid',
  secret: SESSION_SECRET,
  resave: false,
  saveUninitialized: false,
  cookie: {
    httpOnly: true,
    sameSite: 'lax',
    secure: BASE_URL.startsWith('https://'),
    maxAge: 10 * 60 * 1000
  }
}));
app.use(passport.initialize());
app.use(passport.session());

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

app.post('/api/auth/start', (_req, res) => {
  const requestId = crypto.randomBytes(32).toString('hex');
  pendingRequests.set(requestId, {
    status: 'pending',
    createdAt: Date.now(),
    expiresAt: Date.now() + REQUEST_TTL_MS
  });
  res.set('Cache-Control', 'no-store');
  res.json({
    requestId,
    authUrl: `${BASE_URL}/auth/steam?rid=${encodeURIComponent(requestId)}`
  });
});

app.get('/auth/steam', (req, res, next) => {
  const requestId = String(req.query.rid || '');
  const record = pendingRequests.get(requestId);
  if (!/^[a-f0-9]{64}$/.test(requestId) || !record || record.expiresAt < Date.now()) {
    return res.status(400).send('This Chronix sign-in request has expired. Return to the app and try again.');
  }

  req.session.chronixRequestId = requestId;
  req.session.save((error) => {
    if (error) return next(error);
    passport.authenticate('steam')(req, res, next);
  });
});

app.get('/auth/steam/return',
  passport.authenticate('steam', { failureRedirect: '/auth/failed' }),
  (req, res) => {
    const requestId = req.session.chronixRequestId;
    const record = pendingRequests.get(requestId);
    if (!record || record.expiresAt < Date.now()) {
      return res.status(410).send('Chronix sign-in request expired. Return to the app and try again.');
    }

    record.status = 'authorized';
    record.steamId = req.user.steamId;
    res.set('Cache-Control', 'no-store');
    res.type('html').send(`<!doctype html>
      <html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
      <title>Chronix — signed in</title>
      <body style="font:16px system-ui;background:#0b0d16;color:#f5f2ff;display:grid;place-items:center;min-height:90vh">
        <main style="max-width:440px;padding:32px;text-align:center;background:#171b2b;border-radius:20px">
          <h1>Chronix connected</h1><p>Steam confirmed your account. Return to the Chronix app to finish signing in.</p>
        </main>
      </body></html>`);
  }
);

app.get('/auth/failed', (req, res) => {
  const requestId = req.session.chronixRequestId;
  const record = pendingRequests.get(requestId);
  if (record) record.status = 'failed';
  res.status(401).send('Steam sign-in was not completed. Return to Chronix and try again.');
});

app.get('/api/auth/poll/:requestId', (req, res) => {
  const requestId = String(req.params.requestId || '');
  const record = pendingRequests.get(requestId);
  if (!record || record.expiresAt < Date.now()) {
    pendingRequests.delete(requestId);
    return res.status(404).json({ error: 'Sign-in request expired.' });
  }

  res.set('Cache-Control', 'no-store');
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

// Expire abandoned login requests so the in-memory map stays bounded.
setInterval(() => {
  const now = Date.now();
  for (const [requestId, record] of pendingRequests.entries()) {
    if (record.expiresAt <= now) pendingRequests.delete(requestId);
  }
}, 60_000).unref();

app.use((error, _req, res, _next) => {
  console.error('Chronix auth error:', error);
  res.status(500).json({ error: 'Internal authentication error.' });
});

app.listen(PORT, '0.0.0.0', () => {
  console.log(`Chronix auth listening on port ${PORT}`);
});
