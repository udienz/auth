# auth

Central sign-in for the apps under `udienz.web.id`, served at **auth.udienz.web.id**. It runs
[authentik](https://goauthentik.io) as an OpenID Connect (OIDC) provider and identity broker:
apps trust this one provider, and this provider talks to Google (and later Facebook, GitHub and
others).

```
app (e.g. quranweb)  ->  auth.udienz.web.id  ->  Google
                     <-  authorization code <-  callback
app exchanges the code for an ID token, then keeps its own session
```

This repository holds only deployment config and documentation. No secrets are committed.

## Run

```bash
cp .env.example .env            # then fill in PG_PASS and AUTHENTIK_SECRET_KEY
docker compose up -d
```

authentik listens on `127.0.0.1:9000` only (on the Dell it has no published port; see Deploy). Put a reverse proxy (nginx, Caddy or a Cloudflare
tunnel) in front of it for `auth.udienz.web.id` with TLS. An nginx example (with WebSocket
support and the certbot steps) is in `deploy/nginx-auth.conf.example`. First setup: open
`https://auth.udienz.web.id/if/flow/initial-setup/` and create the admin account right away.

## Public pages (home and privacy policy)

Google's OAuth consent screen needs a public home page and a privacy policy link. They are static
files in `public/` (`index.html`, `privacy.html`, `style.css`), served by nginx at
`https://auth.udienz.web.id/` and `https://auth.udienz.web.id/privacy`, not by authentik. Each
deploy runs `scripts/render-public.sh`, which copies them to `site/` (git-ignored) and fills in
the contact from `PRIVACY_CONTACT_EMAIL` in the server's `.env` (the address is not in git). The
nginx locations are in `deploy/nginx-auth.conf.example`; add them to the live site config once and
reload nginx. nginx must be able to reach `/srv/auth/site`, so run `chmod o+x /srv/auth` once (it
allows entering the directory only; its files stay private). Edit `privacy.html` whenever what the service stores or who receives it changes.

## Deploy (on the Dell)

authentik runs on the Dell 5070 in `/srv/auth` (since 2026-12-08; before that on the VPS). The Dell
sits behind CGNAT, so GitHub Actions cannot reach it over SSH and there is no deploy workflow.

- **CI** (`ci.yml`, every push to `main` and every PR): validates `docker-compose.yml` and the Dell
  override, checks that the hardening in `CLAUDE.md` is still there, runs shellcheck, and refuses
  tracked secrets.
- **Deploy** is run by hand on the Dell: `cd /srv/auth && git fetch origin main &&
  bash scripts/deploy.sh "$(git rev-parse origin/main)"` (or a release tag's commit). It dumps
  the database to `backups/` first (last 7 kept), pulls the pinned image, restarts the stack and
  waits for `ak healthcheck`. Roll back by passing an older commit.
- **Backups**: `scripts/backup.sh` runs daily from `deploy/auth-backup.timer` (last 14 kept in
  `backups/`). The dumps sit on the same disk as the data, so copy them elsewhere as well.

There is one authentik instance (`/srv/auth`) and no separate QA stack: a second one
costs about 1.3 GB of RAM, which the server cannot spare. The hostnames `auth.udienz.web.id` and
`auth-qa.udienz.web.id` both reach it. Apps register one OIDC application per environment
(for example quranweb and quranweb-qa), and a Brand per hostname (Customization, Brands) can give
each its own look. This is not isolation: both hostnames see the same users and configuration.
Test upgrades on a temporary second stack, and read the release notes first.

One-time server setup on the Dell: clone this repository to `/srv/auth`, create `.env` there from
`.env.example` and add `COMPOSE_FILE=docker-compose.yml:compose.dell.yaml`, run
`docker network create edge-net`, and install the units in `deploy/` (`auth-backup.service` and
`.timer`) under `/etc/systemd/system/`. `compose.dell.yaml` drops the published port: the edge
nginx reaches the server as `authentik:9000` over `edge-net` (its config is in the workspace repo,
`docs/dell-edge`).

## Add Google as a login source

1. In Google Cloud Console create an OAuth client (type Web application). Authorized redirect
   URI: `https://auth.udienz.web.id/source/oauth/callback/google/`.
2. In authentik: Directory, Federation and Social login, create a Google OAuth source with that
   client ID and secret, and use the slug `google`.
3. Add the source to the identification stage of the default authentication flow so the
   "Login with Google" button appears.

## Register an app (OIDC client)

For each app, create an OAuth2/OpenID provider and an application in authentik:

- Client type: confidential, with PKCE enabled.
- Redirect URI: exactly the app's callback URL (no wildcards), e.g.
  `https://quranweb.udienz.web.id/api/auth/callback/authentik`.
- Scopes: `openid email profile`.
- Subject mode: hashed user ID (stable and not an email address).

The app then uses a standard OIDC library with the issuer
`https://auth.udienz.web.id/application/o/<app-slug>/` (discovery document at
`.well-known/openid-configuration`). The app stores only the `sub` claim as the user key.

### Registered apps

| Application | Slug | Redirect URIs (Authorization) | Redirect URIs (Logout) | Notes |
|---|---|---|---|---|
| Quranweb (production) | `quranweb` | `https://quranweb.udienz.web.id/api/auth/callback/authentik` | `https://quranweb.udienz.web.id/` | Path confirmed (Better Auth). Uses the verified-email scope mapping below. |
| Quranweb QA | `quranweb-qa` | `https://quranweb-qa.udienz.web.id/api/auth/callback/authentik`, `http://localhost:3000/api/auth/callback/authentik` | `https://quranweb-qa.udienz.web.id/`, `http://localhost:3000/` | The localhost URIs are for local development and exist only on this app. Uses the verified-email scope mapping below. |
| Video Engines | `video-engines` | `https://video-engine.udienz.web.id/api/v1/owner/callback` | None | Owner login of the temporary VPS deployment (created 2026-12-01). Scopes `openid profile` (since 2026-12-02, so the dashboard can show the `name` claim), authorization code grant only. The API accepts one configured `sub`, and only the owner's user may open the app (policy binding, see below). |
| Video Engines Dev | `video-engines-dev` | `https://video-engine-dev.udienz.web.id/api/v1/owner/callback` | None | Owner login of the review stack on the Dell (created 2026-12-09, same settings as `video-engines`: scopes `openid profile`, authorization code grant only, hashed user ID subject). Only the owner's user may open it (one user binding, order 0). |
| Gatus | `gatus` | `https://gatus.udienz.web.id/authorization-code/callback` | None | Monitoring dashboard on the VPS (created 2026-12-20). Client ID `gatus-dashboard`, scopes `openid email profile`, grant type `authorization_code` only, `sub_mode=hashed_user_id`. Restricted to two users: `udienz@gmail.com` and `mahyuddin.susanto@gmail.com` (user bindings, see below). |
| Portainer | `portainer` | `https://portainer.udienz.web.id/` | None | Docker management for the Dell host, served from the VPS (created 2026-12-20). Client ID `portainer-dashboard`, scopes `openid email profile`, grant types `authorization_code` and `refresh_token`, `sub_mode=hashed_user_id`. Restricted to two users: `udienz@gmail.com` and `mahyuddin.susanto@gmail.com`. Portainer maps the `preferred_username` claim to its user name; both accounts are pre-created as administrators. |
| 9Router | `9router` | `https://9router.udienz.web.id/api/auth/oidc/callback` | None | Dashboard login of the AI router on the Dell (created 2026-12-15). Client ID `9router-dashboard`, scopes `openid profile email` (default mappings), grant type `authorization_code` only, owner-only (see below). 9Router keeps its password login alongside (`authMode` both). |
| OmniRoute | `omniroute` | `https://omniroute.udienz.web.id/api/auth/oidc/callback` | None | Dashboard login of the AI router on the Dell (created 2026-12-21). Client ID `omniroute-dashboard`, scopes `openid profile email` with the verified-email mapping below, grant type `authorization_code` only, `sub_mode=hashed_user_id`, PKCE `S256`. Restricted to two users: `udienz@gmail.com` and `mahyuddin.susanto@gmail.com` (user bindings). OmniRoute also allows only those two emails in its own `oidcAllowedSubjects` list and keeps password login as fallback. |

All eight use implicit consent, a confidential client and the self-signed signing key (RS256). The
quranweb apps use the scopes `openid email profile`. Clients must use PKCE with `S256`. Client secrets live only in
each app's server environment, never in git. Update this table whenever an app or redirect URI
changes.

A Logout URI (type Logout, matching mode strict) is where authentik sends the reader after an app signs them out
through the provider's `end-session` endpoint (RP-initiated logout). authentik 2026.8 honours
`post_logout_redirect_uri` only for a registered Logout URI and only with `id_token_hint`. With no Logout URI on a
provider it ignores the parameter, and the reader ends on `https://auth.udienz.web.id/`.

### Restricting an app to one user (Video Engines)

Anyone with a Google account can sign in through the `google` source, and an app with no policy binding
accepts every such user. quranweb is public on purpose. Video Engines is not: its API refuses any `sub`
but the owner's, and on 2026-12-02 a user binding was added to its application so authentik stops
other users earlier and issues them no token. It is one binding of type user, order 0, enabled, not
negated, on the application `video-engines` (Applications, the application, Policy / Group / User
Bindings, Bind existing user), pointing at the owner's user. The application's policy engine mode stays
`any`: with at least one binding, a user who matches none is denied. Checked with authentik's policy
engine: the owner is allowed, the other Google user and the other internal user are denied. To undo it,
delete the binding. A new private app needs its own binding. 9Router is private in the same way (bindings for `akadmin` and the owner's Google-linked user, created 2026-12-15), because anyone who signs in through OIDC gets its dashboard, which holds every provider key.

Gatus has the same restriction with two bindings instead of one: the users `udienz@gmail.com`
and `mahyuddin.susanto@gmail.com`, order 0, enabled, on the application `gatus` (2026-12-20).
Anyone else stops at authentik and never reaches the dashboard.

The Video Engines provider also has the `profile` scope mapping (`authentik default OAuth Mapping:
OpenID 'profile'`); with only the `openid` mapping the `name` claim is never sent.

### Sign-in sources and account types

Google (slug `google`) is the only source. Its user matching mode is "Link users on unique
identifier", so a Google login never merges into an existing local account, even with the same
email. People who sign in through a source are `external` users: they can sign in to apps but
cannot open the authentik interface. The only admin is the local `akadmin` account, with
a strong password and MFA. The Google OAuth app is in Testing mode (test users only) until
the privacy policy page exists (`/privacy`, see Public pages); set the Google consent screen's
home page and privacy policy link to `https://auth.udienz.web.id/` and
`https://auth.udienz.web.id/privacy`, with `udienz.web.id` as an authorized domain.

### Scope mapping for `email` (verified email)

authentik's default `email` mapping always sends `"email_verified": false`, so apps that require a
verified email (quranweb's admin page) could never trust one. Both quranweb providers (`quranweb`,
`quranweb-qa`) use a custom scope mapping instead of the default one (created 2026-11-18):

- Name: `udienz: OpenID email (verified when from Google)`, scope `email`.
- `email_verified` is `true` for users linked to the `google` source that are either **external** (created by
  that source; they cannot change their email themselves) or the **superuser** `akadmin`, which the owner linked to
  their Google account (owner's decision, 2026-11-18, so that address can be an app admin). Every other internal
  account stays `false`, because its email was typed by hand. Do not change it to always `true`: an internal account
  created with someone else's address would then be trusted as that person.

```python
from authentik.core.models import UserSourceConnection, UserTypes
linked = UserSourceConnection.objects.filter(user=request.user, source__slug="google").exists()
verified = linked and (request.user.type == UserTypes.EXTERNAL or request.user.is_superuser)
return {"email": request.user.email, "email_verified": verified}
```

A new app that needs a verified email should use this mapping too (Providers > the provider >
Advanced protocol settings > Scopes: remove the default `email` mapping, add this one).

## Operations

- Back up the PostgreSQL volume and `data/` regularly, and keep a copy off the server.
- Upgrade one authentik release at a time (change `AUTHENTIK_TAG`), reading the release notes.
- If this provider is down, nobody can start a new sign-in. Apps keep their own sessions until
  they expire, so keep those sessions reasonably long.
