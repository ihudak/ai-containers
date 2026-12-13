# Figma — Figma's remote MCP server in restricted mode

```bash
figma=ON    # allowlist Figma's remote MCP server and its sign-in
```

An allowlist-only key: nothing is installed. Claude Code talks to an HTTP MCP server itself, so with the key on, an agent in restricted mode can use [Figma's remote MCP server](https://developers.figma.com/docs/figma-mcp-server/remote-server-installation) (`https://mcp.figma.com/mcp`): read a design's structure, variables and screenshots, generate code from a frame, fetch its images and icons — and write into Figma too, see [What it opens](#what-it-opens). Rebuild (`./build.sh`) after turning it on, and after turning it off: the allowlist is part of the image, so until the rebuild the image keeps allowing these hosts. A launch in between warns that the image was not built from the build-time settings in `sandbox.conf`.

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

The first two come from the server's own OAuth metadata (`https://mcp.figma.com/.well-known/oauth-authorization-server`). The third was measured: without it, restricted mode blocks every asset download; with all three, a frame's 27 assets (SVG icons and PNG photos) downloaded and nothing else was blocked (2026-12-12). Not measured: the server's write, upload and video-export tools. A further host one of them needs is blocked in restricted mode, and `.agent-blocked/blocked-domains.txt` names it.

## What it opens

With the key on and the server signed in, restricted mode no longer stops data leaving through Figma. Figma's server writes as well as reads: its tools, as listed on 2026-12-12, create and edit files (`use_figma`, `create_new_file`), upload images and SVGs into a file (`upload_assets`) and send feedback to Figma (`send_feedback`). The sign-in's scope, `mcp:connect`, is the only scope Figma offers, so it limits none of this: the agent can change every file you can edit. `api.figma.com` also accepts any Figma token, not only yours, so a token planted in what the agent reads reaches its owner's files the same way. `www.figma.com` serves Figma's whole web app besides the asset links. Turn the key on only in a group where a way out through Figma is acceptable; to close it, set `figma=OFF` and rebuild.

## What it does not cover

- **Figma's desktop-app server** (`http://127.0.0.1:3845/mcp`, Dev Mode). It listens on the host's own loopback, which a container cannot reach, and restricted mode does not let a container reach the host at all. Use the remote server.
- **Community servers that take a personal access token**, such as Framelink (`figma-developer-mcp`). They call Figma's REST API (`api.figma.com`, which this key allows), whose image links point at Amazon S3 (`figma-alpha-api.s3.us-west-2.amazonaws.com`), not at a Figma host. To download images, add that host to `allowlist-domains.d/custom.txt`, knowing that the firewall admits the addresses it resolves to, which S3 shares with every other bucket in that region. Pass the token without committing it: export `FIGMA_API_KEY` in your host shell, set `SANDBOX_ENV_PASSTHROUGH=FIGMA_API_KEY` in `sandbox.local.env`, and list the bare name `FIGMA_API_KEY` in `container.env` (see [configuration](../configuration.md)).

---

[← Components](README.md) · [Documentation index](../README.md)
