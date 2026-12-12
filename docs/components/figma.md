# Figma — Figma's remote MCP server in restricted mode

```bash
figma=ON    # allowlist Figma's remote MCP server and its sign-in
```

An allowlist-only key: nothing is installed. Claude Code talks to an HTTP MCP server itself, so with the key on, an agent in restricted mode can use [Figma's remote MCP server](https://developers.figma.com/docs/figma-mcp-server/remote-server-installation) (`https://mcp.figma.com/mcp`): read a design's structure, variables and screenshots, and generate code from a frame. Rebuild after turning it on (`./build.sh`): the allowlist is part of the image.

## Set it up — once per container group

The server and its sign-in are stored in the group's Claude Code settings, so every project of the group shares them.

1. In a container, register the server:

   ```bash
   claude mcp add --transport http --scope user figma https://mcp.figma.com/mcp
   ```

2. In Claude Code, run `/mcp`, pick **figma**, then **Authenticate**. Claude Code prints a Figma URL: open it in your browser on the host and click **Allow Access**.
3. The browser then goes to `http://localhost:<port>/callback?code=…&state=…` and fails to load it. That is expected: the address is Claude Code's listener **inside the container**, and the host's `localhost` is not the container's. Copy the whole URL from the address bar and paste it into Claude Code, which asks for it when the redirect does not arrive. Claude Code then shows figma as connected. Do it within a few minutes: the code in the URL is single-use and short-lived.

`claude mcp list` shows the server as **connected**; **Needs authentication** means the sign-in did not finish — repeat steps 2 and 3. Figma accepts the clients on [its supported list](https://help.figma.com/hc/en-us/articles/35281350665623-Figma-MCP-collection-How-to-set-up-the-Figma-remote-MCP-server); Claude Code is one.

## What it allows

`allowlist-domains.d/figma.txt`:

| Host | For |
|---|---|
| `mcp.figma.com` | the MCP endpoint itself |
| `api.figma.com` | the OAuth issuer: the token exchange after you sign in, the silent refresh of an expired token, and the client registration Claude Code makes the first time |
| `www.figma.com` | the download links the server gives for a frame's images and icons (`https://www.figma.com/api/mcp/asset/<id>`) |

The first two come from the server's own OAuth metadata (`https://mcp.figma.com/.well-known/oauth-authorization-server`). The third was measured: without it, restricted mode blocks every asset download; with all three, a frame's 27 assets (SVG icons and PNG photos) downloaded and nothing else was blocked (2026-12-12). `www.figma.com` also serves Figma's web app; the agent has no Figma session there, only the MCP sign-in, whose scope is `mcp:connect`.

## What it does not cover

- **Figma's desktop-app server** (`http://127.0.0.1:3845/mcp`, Dev Mode). It listens on the host's own loopback, which a container cannot reach, and restricted mode does not let a container reach the host at all. Use the remote server.
- **Community servers that take a personal access token**, such as Framelink (`figma-developer-mcp`). They call Figma's REST API (`api.figma.com`, which this key allows) and download images from hosts of their own: add those to `allowlist-domains.d/custom.txt`. Pass the token without committing it: export `FIGMA_API_KEY` in your host shell, set `SANDBOX_ENV_PASSTHROUGH=FIGMA_API_KEY` in `sandbox.local.env`, and list the bare name `FIGMA_API_KEY` in `container.env` (see [configuration](../configuration.md)).
