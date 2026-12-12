# `figma=` key: Figma's remote MCP server in restricted mode — design

**Status:** approved 2026-12-11 (a short design for a small change, approved in conversation)

## Intent

An agent in a restricted-mode container should be able to use Figma's official
remote MCP server (`https://mcp.figma.com/mcp`) by turning one key on in
`sandbox.conf`, without the user adding Figma's hosts to `custom.txt` by hand.

## Goals, non-goals

- Goal: `figma=ON` allowlists what the remote server and its sign-in need from
  inside the container; `figma=OFF` (the default) adds nothing.
- Goal: the docs say how to register the server and how to finish its OAuth
  sign-in from a container, whose `localhost` callback the host browser cannot reach.
- Non-goal: installing anything. Claude Code speaks HTTP MCP itself; the
  server is registered per group by the user (`claude mcp add`).
- Non-goal: Figma's desktop-app server (`127.0.0.1:3845`): it listens on the
  host's loopback, which a container cannot reach and restricted mode forbids.
- Non-goal: community servers that take a personal access token (Framelink):
  `custom.txt` covers them.

## Approaches

1. **An allowlist-only `ON | OFF` key, like `expo`** (chosen). One fragment,
   gated with `is_enabled`; nothing in the image.
2. Hosts in each project's `custom.txt`. Rejected by the user: every project
   repeats them and nothing says why they are there.
3. A `tools.d/` descriptor. Rejected: that model installs a CLI, and Figma has
   no official CLI.

## Design

- `sandbox.conf`: `figma=OFF`, `ON | OFF` in capitals, in its own section, with
  the register-and-sign-in steps in its comment.
- `build.sh`: `figma` joins `android-sdk` and `expo` in the `ON | OFF`
  validation loop; `generate_allowlists` includes `allowlist-domains.d/figma.txt`
  when `is_enabled figma`.
- `allowlist-domains.d/figma.txt`: `mcp.figma.com` (the MCP endpoint) and
  `api.figma.com` (OAuth issuer: token, refresh, dynamic client registration),
  both from the server's own metadata
  (`https://mcp.figma.com/.well-known/oauth-authorization-server`).
  `www.figma.com/oauth/mcp` (the consent page) opens in the host's browser and
  is not needed in the container. Any further host the asset tools reach is
  measured in a discovery-mode session before the change ships.
  Measured 2026-12-12 in restricted mode instead (the blocked log names what a
  missing host costs just as well): sign-in, reading a file and a screenshot
  needed nothing more, but the server's asset download links are
  `https://www.figma.com/api/mcp/asset/<id>`, so `www.figma.com` is added. With
  it, a frame's 27 assets downloaded and nothing else was blocked.
- Docs: `docs/components/figma.md` (register, sign in, what is allowed and
  why), a row in `docs/components/README.md`, the key in AGENTS.md's list, a
  CHANGELOG entry.

## Left to the builder

The section's position in `sandbox.conf`, and wording.
