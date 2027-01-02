FROM ubuntu:24.04
LABEL org.opencontainers.image.title="AI Sandbox Container" \
      org.opencontainers.image.description="Isolated Docker workspace for AI coding agents with deny-by-default firewall" \
      org.opencontainers.image.source="https://github.com/ihudak/ai-containers" \
      org.opencontainers.image.licenses="MIT"
ENV DEBIAN_FRONTEND=noninteractive
SHELL ["/bin/bash", "-euo", "pipefail", "-c"]

# Sandbox user: created at container startup by the entrypoint using
# the SANDBOX_UID/SANDBOX_GID env vars that sandbox.sh passes automatically
# (defaults to the host user's id -u / id -g).
# No user is baked into the image so that the same image works for every
# team member without rebuilding.

# ── Essential packages ──────────────────────────────────────────────────────────
# libatomic1 is for node: from Node 26 the official Linux binaries (x64 and
# arm64) link libatomic.so.1, which ubuntu:24.04 does not ship (Node 24 did not
# need it). The pyenv layer's build-essential pulls it in as a gcc dependency,
# and the cleanup purge's --auto-remove takes it away again. Without it here,
# once Node 26 became the LTS (2026-10-28), an image with none of yarn, pnpm,
# bun, angular-cli or playwright built with a node that died at exec
# ("libatomic.so.1: cannot open shared object file"), npm and every
# npm-installed agent with it; an image with one of them failed to build at
# that layer's npm; only KEEP_BUILD_TOOLCHAIN images, whose toolchain layer
# brings build-essential back, were unaffected. Installed here, it is manual
# and survives both purges. Case 310 runs node, npm and npx; mutation
# 311-libatomic-not-installed drops it.
RUN apt-get update && apt-get install -y --no-install-recommends \
  ca-certificates curl gnupg lsb-release \
  git vim grep mc jq \
  wget iputils-ping \
  rsync \
  iptables ipset dnsutils \
  openssh-client \
  libcap2-bin \
  unzip zip \
  libatomic1 \
  tcpdump \
  tshark && \
  rm -rf /var/lib/apt/lists/*

# ── nvm + Node.js ───────────────────────────────────────────────────────────────
# nvm is always installed; the latest LTS is always present (required by AI agents),
# or, on the day a release becomes LTS before its checksums are published, the LTS
# release before it, with a WARNING (install-node-lts.sh; bugs review BLD-9).
# NODE_EXTRA_VERSIONS: space-separated list of additional versions to install.
ARG NODE_EXTRA_VERSIONS=""
ENV NVM_DIR=/opt/nvm
# Pin nvm to a release tag for reproducibility and supply-chain safety.
# Configured via nvm-version in sandbox.conf; this default is the fallback.
# Check https://github.com/nvm-sh/nvm/releases for newer versions.
ARG NVM_VERSION=v0.42.0
# RETRIED, AND FETCHED BEFORE IT IS RUN. raw.githubusercontent.com fails
# intermittently: measured 2026-08-31, several builds in one morning could not
# fetch v0.40.6 while v0.40.7 succeeded, and v0.40.6 worked again later. Nothing
# about the tag had changed. `--retry-all-errors` because the failures are not
# only the transient classes curl retries by default; a genuinely missing tag
# still fails, five attempts later and no less clearly.
#
# `-f` IS A PRECONDITION OF ALL OF THAT, not a tidiness flag. Without it curl
# treats an HTTP error as a successful transfer of an error page: it exits 0,
# writes the body to the output file, and `--retry-all-errors` has nothing to
# retry because nothing failed. Three fetches here shipped in exactly that
# state — kubectl, aws-cli and azure-cli — so the retry they were given was
# inert, and `curl -LO` on a 404 left a 260-byte XML error document that
# `install kubectl /usr/local/bin/kubectl` then installed as the binary.
# Measured, not reasoned: without `-f`, rc=0 and the file is the error page;
# with it, rc=22 and the transfer is retried.
#
# `-o` then `bash FILE`, not `curl | bash`: a pipe hands bash whatever arrived,
# so a TRUNCATED download executes its prefix and reports success. With a file,
# a short read is curl's failure and the build stops there.
# RETRY THE INSTALLER, NOT ONLY ITS DOWNLOAD. The curl below is retried; what it
# downloads is not. nvm's install.sh defaults to install_nvm_from_git, which runs
# a bare `git clone --depth=1` against github.com with no retry of its own.
#
# Measured 2026-09-02, not reasoned: `fatal: could not read Username for
# 'https://github.com'` — GitHub answering an unauthenticated clone of a PUBLIC
# repo with 401, which is what it does when rate-limiting an IP — failed all
# three image variants and therefore all 36 integration cases, and the identical
# build succeeded on the next attempt with nothing changed. The v0.40.6 incident
# was the same class reached from the other side.
#
# v0.9.9 decided a build-time fetch must survive a transient failure;
# tests/test-build-fetch-retry.sh enforces that for every `curl` and CANNOT see a
# fetch a vendor's own installer makes. install-node-lts.sh's loop is where that
# gap is closed for the one installer with recorded failures: a clean slate per
# attempt (a half-finished clone leaves $NVM_DIR/.git, which install.sh takes
# for an installed nvm), `nvm install --lts` inside it, and, from the third
# attempt, the previous LTS line when only the newest will not install (on the
# day a line becomes LTS its checksums can lag; bugs review BLD-9). A script,
# not inline, so tests/test-install-node-lts.sh can drive it.
COPY install-node-lts.sh /tmp/install-node-lts.sh
RUN --mount=type=secret,id=github_token \
    # MODE AT CREATION, not by umask afterwards. `: > file` creates it with the
    # DEFAULT umask (0644 for root) and a later redirect does NOT change an
    # existing file's mode — so the `(umask 077; … > cfg)` this replaces was a
    # no-op. Measured: 644 pre-created vs 600 created under the umask.
    # `install -m 600 /dev/null` forces the mode either way and leaves it empty,
    # which is also what makes `curl -K` valid when there is no token.
    install -m 600 /dev/null /tmp/gh-curl.cfg; \
    if [ -s /run/secrets/github_token ]; then \
      GH_TOKEN="$(cat /run/secrets/github_token)"; export GH_TOKEN; \
      export GIT_CONFIG_COUNT=1 \
        GIT_CONFIG_KEY_0="credential.https://github.com.helper" \
        GIT_CONFIG_VALUE_0='!f() { echo username=x-access-token; echo "password=$GH_TOKEN"; }; f'; \
      printf 'header = "Authorization: Bearer %s"\n' "$GH_TOKEN" > /tmp/gh-curl.cfg; \
    fi; \
    mkdir -p "$NVM_DIR" && \
    # THE TOKEN IS HEADROOM, SO A BAD ONE MUST NOT BE FATAL — AND WITHOUT THIS
    # FALLBACK IT IS. The git half of this layer keeps that property for free:
    # git tries anonymously and only presents the credential WHEN CHALLENGED, so
    # a stale token costs nothing on a public clone. curl has no such protocol —
    # `-K` puts the header on the very first request, unconditionally.
    #
    # Measured 2026-09-03 against this exact URL, through a config file:
    #     no token (empty config)   200
    #     a valid token             200
    #     a STALE / WRONG token     404   <- and `-f` makes that fail the build
    #
    # GitHub answers a credential it will not honour with 404, not 401, so the
    # symptom is INDISTINGUISHABLE from "the vendor moved the installer" — the
    # very diagnosis the `-f` on this line exists to make loud. A token rotated
    # in `gh` but stale in a shell profile is a case AGENTS.md already documents
    # as live, and before this fallback it turned a build that works anonymously
    # into one that cannot build at all.
    #
    # So: authenticated first (that is the headroom), anonymous if it fails.
    # A bad token now costs one wasted retry budget instead of the image.
    if ! curl -K /tmp/gh-curl.cfg -fsSL --retry 5 --retry-delay 2 --retry-all-errors \
           -o /tmp/nvm-install.sh \
           "https://raw.githubusercontent.com/nvm-sh/nvm/${NVM_VERSION}/install.sh"; then \
      echo "nvm installer: authenticated fetch failed, retrying anonymously (is GITHUB_TOKEN stale?)" >&2; \
      curl -fsSL --retry 5 --retry-delay 2 --retry-all-errors \
        -o /tmp/nvm-install.sh \
        "https://raw.githubusercontent.com/nvm-sh/nvm/${NVM_VERSION}/install.sh"; \
    fi && \
    bash /tmp/install-node-lts.sh /tmp/nvm-install.sh && \
    rm -f /tmp/nvm-install.sh /tmp/gh-curl.cfg /tmp/install-node-lts.sh && \
    # Install any extra versions requested
    if [ -n "$NODE_EXTRA_VERSIONS" ]; then \
      for ver in $NODE_EXTRA_VERSIONS; do \
        for attempt in 1 2 3 4 5; do \
          if bash -c "source $NVM_DIR/nvm.sh && nvm install $ver"; then break; fi; \
          if [ "$attempt" = 5 ]; then \
            echo "node $ver failed after 5 attempts" >&2; exit 1; \
          fi; \
          bash -c "source $NVM_DIR/nvm.sh && { nvm deactivate || true; nvm uninstall $ver || true; }" >/dev/null 2>&1 || true; \
          sleep $((attempt * 15)); \
        done; \
      done; \
    fi && \
    # Symlink the default node/npm/npx into PATH for non-nvm shells
    bash -c "source $NVM_DIR/nvm.sh && \
      ln -sf \$(nvm which default) /usr/local/bin/node && \
      ln -sf \$(dirname \$(nvm which default))/npm /usr/local/bin/npm && \
      ln -sf \$(dirname \$(nvm which default))/npx /usr/local/bin/npx"
# Make nvm available in all bash shells
RUN printf '\nexport NVM_DIR=%s\n[ -s "$NVM_DIR/nvm.sh" ] && source "$NVM_DIR/nvm.sh"\n' "$NVM_DIR" \
      >> /etc/bash.bashrc

# ── SDKMAN + JVM toolchains ─────────────────────────────────────────────────────
# SDKMAN is installed system-wide under /opt/sdkman so it works for any user.
# OPENJDK_VERSIONS / GRAALVM_VERSIONS / KOTLIN_VERSIONS / SCALA_VERSIONS /
# MAVEN_VERSIONS / GRADLE_VERSIONS: space-separated version lists.
ARG INSTALL_SDKMAN=0
ARG OPENJDK_VERSIONS=""
ARG GRAALVM_VERSIONS=""
ARG GRAALVM_ORACLE_VERSIONS=""
ARG KOTLIN_VERSIONS=""
ARG SCALA_VERSIONS=""
ARG MAVEN_VERSIONS=""
ARG GRADLE_VERSIONS=""
ENV SDKMAN_DIR=/opt/sdkman
RUN if [ "$INSTALL_SDKMAN" = "1" ]; then \
      curl -fsSL --retry 5 --retry-delay 2 --retry-all-errors -o /tmp/sdkman.sh "https://get.sdkman.io" && \
      SDKMAN_DIR="$SDKMAN_DIR" bash /tmp/sdkman.sh && rm -f /tmp/sdkman.sh && \
      chmod -R a+rX "$SDKMAN_DIR"; \
    fi
# Install each requested JVM candidate in a separate RUN so layer caching is useful.
# `|| exit 1` in every loop below: the nested `bash -c` does not get the SHELL's -e,
# so a loop's status was its LAST iteration's, and a bad version that was not last
# built green without it (bugs review BLD-2; tests/test-dockerfile-layers.sh).
RUN if [ "$INSTALL_SDKMAN" = "1" ] && [ -n "$OPENJDK_VERSIONS" ]; then \
      bash -c "source $SDKMAN_DIR/bin/sdkman-init.sh && \
        for ver in $OPENJDK_VERSIONS; do sdk install java \${ver}-tem || exit 1; done"; \
    fi
RUN if [ "$INSTALL_SDKMAN" = "1" ] && [ -n "$GRAALVM_VERSIONS" ]; then \
      bash -c "source $SDKMAN_DIR/bin/sdkman-init.sh && \
        for ver in $GRAALVM_VERSIONS; do sdk install java \${ver}-graalce || exit 1; done"; \
    fi
RUN if [ "$INSTALL_SDKMAN" = "1" ] && [ -n "$GRAALVM_ORACLE_VERSIONS" ]; then \
      bash -c "source $SDKMAN_DIR/bin/sdkman-init.sh && \
        for ver in $GRAALVM_ORACLE_VERSIONS; do sdk install java \${ver}-graal || exit 1; done"; \
    fi
# Set the default JDK once after all JVM installs to avoid race conditions.
# Priority: first OpenJDK version > first GraalVM CE > first GraalVM Oracle.
RUN if [ "$INSTALL_SDKMAN" = "1" ]; then \
      default_id="" && \
      if [ -n "$OPENJDK_VERSIONS" ]; then \
        default_id="$(echo $OPENJDK_VERSIONS | awk '{print $1}')-tem"; \
      elif [ -n "$GRAALVM_VERSIONS" ]; then \
        default_id="$(echo $GRAALVM_VERSIONS | awk '{print $1}')-graalce"; \
      elif [ -n "$GRAALVM_ORACLE_VERSIONS" ]; then \
        default_id="$(echo $GRAALVM_ORACLE_VERSIONS | awk '{print $1}')-graal"; \
      fi && \
      if [ -n "$default_id" ]; then \
        bash -c "source $SDKMAN_DIR/bin/sdkman-init.sh && sdk default java $default_id" && \
        ln -sf "$SDKMAN_DIR/candidates/java/current/bin/java"  /usr/local/bin/java && \
        ln -sf "$SDKMAN_DIR/candidates/java/current/bin/javac" /usr/local/bin/javac; \
      fi && \
      # Symlink native-image from the actual GraalVM installation directory,
      # not java/current (which may point to a non-GraalVM JDK like Temurin).
      if [ -n "$GRAALVM_VERSIONS" ]; then \
        graal_id="$(echo $GRAALVM_VERSIONS | awk '{print $1}')-graalce"; \
        ln -sf "$SDKMAN_DIR/candidates/java/$graal_id/bin/native-image" /usr/local/bin/native-image 2>/dev/null || true; \
      elif [ -n "$GRAALVM_ORACLE_VERSIONS" ]; then \
        graal_id="$(echo $GRAALVM_ORACLE_VERSIONS | awk '{print $1}')-graal"; \
        ln -sf "$SDKMAN_DIR/candidates/java/$graal_id/bin/native-image" /usr/local/bin/native-image 2>/dev/null || true; \
      fi; \
    fi
RUN if [ "$INSTALL_SDKMAN" = "1" ] && [ -n "$KOTLIN_VERSIONS" ]; then \
      bash -c "source $SDKMAN_DIR/bin/sdkman-init.sh && \
        for ver in $KOTLIN_VERSIONS; do sdk install kotlin \$ver || exit 1; done" && \
      ln -sf "$SDKMAN_DIR/candidates/kotlin/current/bin/kotlin"  /usr/local/bin/kotlin && \
      ln -sf "$SDKMAN_DIR/candidates/kotlin/current/bin/kotlinc" /usr/local/bin/kotlinc; \
    fi
RUN if [ "$INSTALL_SDKMAN" = "1" ] && [ -n "$SCALA_VERSIONS" ]; then \
      bash -c "source $SDKMAN_DIR/bin/sdkman-init.sh && \
        for ver in $SCALA_VERSIONS; do sdk install scala \$ver || exit 1; done" && \
      ln -sf "$SDKMAN_DIR/candidates/scala/current/bin/scala"  /usr/local/bin/scala && \
      ln -sf "$SDKMAN_DIR/candidates/scala/current/bin/scalac" /usr/local/bin/scalac; \
    fi
RUN if [ "$INSTALL_SDKMAN" = "1" ] && [ -n "$MAVEN_VERSIONS" ]; then \
      bash -c "source $SDKMAN_DIR/bin/sdkman-init.sh && \
        for ver in $MAVEN_VERSIONS; do sdk install maven \$ver || exit 1; done" && \
      ln -sf "$SDKMAN_DIR/candidates/maven/current/bin/mvn" /usr/local/bin/mvn; \
    fi
RUN if [ "$INSTALL_SDKMAN" = "1" ] && [ -n "$GRADLE_VERSIONS" ]; then \
      bash -c "source $SDKMAN_DIR/bin/sdkman-init.sh && \
        for ver in $GRADLE_VERSIONS; do sdk install gradle \$ver || exit 1; done" && \
      ln -sf "$SDKMAN_DIR/candidates/gradle/current/bin/gradle" /usr/local/bin/gradle; \
    fi
# Make SDKMAN available in all bash shells
RUN if [ "$INSTALL_SDKMAN" = "1" ]; then \
      printf '\nexport SDKMAN_DIR=%s\n[ -s "$SDKMAN_DIR/bin/sdkman-init.sh" ] && source "$SDKMAN_DIR/bin/sdkman-init.sh"\n' \
        "$SDKMAN_DIR" >> /etc/bash.bashrc; \
    fi

# ── pyenv + Python ──────────────────────────────────────────────────────────────
# Python is always installed (latest stable). PYTHON_EXTRA_VERSIONS adds more.
ARG PYTHON_EXTRA_VERSIONS=""
ENV PYENV_ROOT=/opt/pyenv
ENV PATH="$PYENV_ROOT/bin:$PYENV_ROOT/shims:$PATH"
# NOT `https://pyenv.run`, AND THAT IS THE POINT. pyenv.run is a 270-byte SHIM
# whose entire body is `curl -s -S -L .../pyenv-installer | bash` — so fetching
# it with `-o` obeyed this file's own rule (stated at the nvm layer: "`-o` then
# `bash FILE`, not `curl | bash`") for the stub, and then broke it for the 2850
# bytes that matter. That inner curl carries no `-f` and no `--retry`, and runs
# in a shell with no `pipefail`, so its exit status is discarded outright.
#
# TRACED, NOT ASSUMED: on a mid-transfer reset curl exits 18 while bash has
# ALREADY executed the prefix, and the pipeline reports bash's status. The
# installer's last four statements are its four `checkout` calls, so a
# truncation after the first yields pyenv with no plugins and EXIT 0 — a
# silently broken image rather than a failed build. The URL below is the one
# pyenv.run resolves to, so this is the same installer, not a new dependency;
# if pyenv moves it, `-f` turns that into a loud 404 instead.
#
# RETRY THE INSTALLER, NOT ONLY ITS DOWNLOAD — the second installer to need it.
# The installer runs FOUR bare `git clone`s — pyenv, pyenv-doctor, pyenv-update,
# pyenv-virtualenv — none of them retried.
#
# Measured 2026-09-02, not reasoned: the first of those four answered `fatal:
# could not read Username for 'https://github.com'` — GitHub answering an
# unauthenticated clone of a PUBLIC repo with 401, which is what it does when
# rate-limiting an IP — and failed the build here. That is the same window and
# the same shape that took the nvm layer above; see its block for why the rule
# in tests/test-build-fetch-retry.sh cannot see a fetch a vendor installer makes.
#
# A CLEAN SLATE PER ATTEMPT IS LOAD-BEARING, for a STRONGER reason than nvm's.
# pyenv-installer refuses to run at all when $PYENV_ROOT exists — "Can not
# proceed with installation. Kindly remove the '...' directory first.", exit 1,
# before it touches the network. With four clones, a partially populated
# $PYENV_ROOT is the LIKELY shape of a rate-limited failure rather than an edge
# case: clone 1 succeeds, clone 3 takes the 401, the directory is left behind.
# Without the reset, attempts 2 and 3 would then fail deterministically — a loop
# that converts one transient 401 into three.
#
# THE TOKEN IS THE HEADROOM; THE LOOP ONLY BUYS TIME. Both clone layers mount the
# same `github_token` BuildKit secret install-tools.sh already uses, and configure
# git to present it when it is there. It stays OPTIONAL — with no secret the
# clones are anonymous exactly as before, so this repo's "GITHUB_TOKEN is a
# rate-limit convenience, never a requirement" position is unchanged.
#
# IT IS A CREDENTIAL HELPER, NOT A URL REWRITE, on purpose. The obvious
# alternative is an `insteadOf` rewrite of the `https://github.com/` remote that
# carries `x-access-token` and the token as the URL's userinfo. That puts the
# token INSIDE the remote URL, and git prints that URL in some failure messages
# — which would publish the token into the build log, the one place a BuildKit
# secret is meant never to reach. The helper keeps it in env only. Env set inside
# a RUN does not persist into the image, and a secret mount is not a layer.
#
# (Spelled out as prose rather than as a literal `https://user:secret@host` URL,
# which is a shape secret scanners match on. Naming the anti-pattern should not
# cost a false positive on every PR that touches this file.)
#
# THE BUDGET IS 5 ATTEMPTS OVER ~150s OF BACKOFF, AND THAT NUMBER IS MEASURED.
# The first version of this loop was 3 attempts over 30s, copied from nvm's. It
# ran against the real window on 2026-09-02 and FAILED ALL THREE: 401 at t=35s,
# t=45s and t=65s of the build, ~31s apart end to end. The identical clone
# succeeded 119s later, from the same host and the same daemon, inside a
# `docker build` — so the window outlasted a 30s budget and had cleared within
# the following two minutes. A retry budget shorter than the transient it exists
# to survive is a loop that only makes the failure take longer to arrive, which
# is what 3x10s was. nvm's loop carries the same budget for the same reason and
# was widened with this one; its numbers had never met a real window.
#
# NOTE THE ASYMMETRY WITH NVM: that loop resets with `rm -rf` THEN `mkdir -p`,
# because install.sh needs $NVM_DIR to exist. Here the mkdir would trip the very
# refusal above, so there must not be one. The guard asserts both directions.
RUN --mount=type=secret,id=github_token \
    # MODE AT CREATION, not by umask afterwards. `: > file` creates it with the
    # DEFAULT umask (0644 for root) and a later redirect does NOT change an
    # existing file's mode — so the `(umask 077; … > cfg)` this replaces was a
    # no-op. Measured: 644 pre-created vs 600 created under the umask.
    # `install -m 600 /dev/null` forces the mode either way and leaves it empty,
    # which is also what makes `curl -K` valid when there is no token.
    install -m 600 /dev/null /tmp/gh-curl.cfg; \
    if [ -s /run/secrets/github_token ]; then \
      GH_TOKEN="$(cat /run/secrets/github_token)"; export GH_TOKEN; \
      export GIT_CONFIG_COUNT=1 \
        GIT_CONFIG_KEY_0="credential.https://github.com.helper" \
        GIT_CONFIG_VALUE_0='!f() { echo username=x-access-token; echo "password=$GH_TOKEN"; }; f'; \
      printf 'header = "Authorization: Bearer %s"\n' "$GH_TOKEN" > /tmp/gh-curl.cfg; \
    fi; \
    apt-get update && apt-get install -y --no-install-recommends \
      build-essential libssl-dev zlib1g-dev libbz2-dev libreadline-dev \
      libsqlite3-dev libncursesw5-dev xz-utils tk-dev libxml2-dev \
      libxmlsec1-dev libffi-dev liblzma-dev && \
    rm -rf /var/lib/apt/lists/* && \
    # Anonymous fallback, for the reason given in full at the nvm layer above: a
    # stale token gets 404 here, `-f` makes that fatal, and the git half of this
    # same layer does not have the problem because git only authenticates when
    # challenged. Measured 2026-09-03: no token 200, valid token 200, stale 404.
    if ! curl -K /tmp/gh-curl.cfg -fsSL --retry 5 --retry-delay 2 --retry-all-errors -o /tmp/pyenv.sh \
           https://raw.githubusercontent.com/pyenv/pyenv-installer/master/bin/pyenv-installer; then \
      echo "pyenv installer: authenticated fetch failed, retrying anonymously (is GITHUB_TOKEN stale?)" >&2; \
      curl -fsSL --retry 5 --retry-delay 2 --retry-all-errors -o /tmp/pyenv.sh \
        https://raw.githubusercontent.com/pyenv/pyenv-installer/master/bin/pyenv-installer; \
    fi && \
    for attempt in 1 2 3 4 5; do \
      rm -rf "$PYENV_ROOT"; \
      if PYENV_ROOT="$PYENV_ROOT" bash /tmp/pyenv.sh; then \
        break; \
      fi; \
      if [ "$attempt" = 5 ]; then \
        echo "pyenv bootstrap failed after 5 attempts" >&2; exit 1; \
      fi; \
      sleep $((attempt * 15)); \
    done && \
    rm -f /tmp/pyenv.sh /tmp/gh-curl.cfg && \
    chmod -R a+rX "$PYENV_ROOT" && \
    # Always install latest stable Python (sort -V for correct ordering with 3.20+)
    latest=$("$PYENV_ROOT/bin/pyenv" install --list | grep -E '^\s+3\.[0-9]+\.[0-9]+$' | tr -d ' ' | sort -V | tail -1) && \
    for attempt in 1 2 3 4 5; do \
      if "$PYENV_ROOT/bin/pyenv" install -f "$latest"; then break; fi; \
      if [ "$attempt" = 5 ]; then \
        echo "python $latest failed after 5 attempts" >&2; exit 1; \
      fi; \
      sleep $((attempt * 15)); \
    done && \
    "$PYENV_ROOT/bin/pyenv" global "$latest" && \
    # Install extra versions
    if [ -n "$PYTHON_EXTRA_VERSIONS" ]; then \
      for ver in $PYTHON_EXTRA_VERSIONS; do \
        for attempt in 1 2 3 4 5; do \
          if "$PYENV_ROOT/bin/pyenv" install -f "$ver"; then break; fi; \
          if [ "$attempt" = 5 ]; then \
            echo "python $ver failed after 5 attempts" >&2; exit 1; \
          fi; \
          sleep $((attempt * 15)); \
        done; \
      done; \
    fi && \
    # Symlink python3/pip3/uvx into PATH
    ln -sf "$PYENV_ROOT/shims/python3" /usr/local/bin/python3 && \
    ln -sf "$PYENV_ROOT/shims/pip3"    /usr/local/bin/pip3 && \
    pip3 install uv && \
    ln -sf "$PYENV_ROOT/shims/uvx" /usr/local/bin/uvx
RUN printf '\nexport PYENV_ROOT=%s\nexport PATH="$PYENV_ROOT/bin:$PYENV_ROOT/shims:$PATH"\n' \
      "$PYENV_ROOT" >> /etc/bash.bashrc

# ── rustup + Rust ───────────────────────────────────────────────────────────────
# RUST_TOOLCHAIN: stable | beta | nightly | specific version, or empty to skip.
ARG RUST_TOOLCHAIN=""
ENV RUSTUP_HOME=/opt/rustup
ENV CARGO_HOME=/opt/cargo
ENV PATH="$CARGO_HOME/bin:$PATH"
RUN if [ -n "$RUST_TOOLCHAIN" ]; then \
      curl -fsSL --retry 5 --retry-delay 2 --retry-all-errors -o /tmp/rustup.sh https://sh.rustup.rs && \
        RUSTUP_HOME="$RUSTUP_HOME" CARGO_HOME="$CARGO_HOME" \
        sh /tmp/rustup.sh -y --no-modify-path --default-toolchain "$RUST_TOOLCHAIN" && \
      rm -f /tmp/rustup.sh && \
      chmod -R a+rX "$RUSTUP_HOME" "$CARGO_HOME"; \
    fi
RUN if [ -n "$RUST_TOOLCHAIN" ]; then \
      printf '\nexport RUSTUP_HOME=%s\nexport CARGO_HOME=%s\nexport PATH="$CARGO_HOME/bin:$PATH"\n' \
        "$RUSTUP_HOME" "$CARGO_HOME" >> /etc/bash.bashrc; \
    fi

# ── Go ──────────────────────────────────────────────────────────────────────────
# GO_VERSION: e.g. "1.24.2", or empty to skip.
ARG GO_VERSION=""
ENV GOROOT=/usr/local/go
ENV PATH="$GOROOT/bin:$PATH"
RUN if [ -n "$GO_VERSION" ]; then \
      ARCH=$(uname -m | sed 's/x86_64/amd64/; s/aarch64/arm64/') && \
      curl -fsSL --retry 5 --retry-delay 2 --retry-all-errors "https://go.dev/dl/go${GO_VERSION}.linux-${ARCH}.tar.gz" \
        | tar xz -C /usr/local && \
      ln -sf /usr/local/go/bin/go   /usr/local/bin/go && \
      ln -sf /usr/local/go/bin/gofmt /usr/local/bin/gofmt; \
    fi
# Add ~/go/bin to PATH for all users so `go install` tools are immediately usable.
RUN if [ -n "$GO_VERSION" ]; then \
      printf '\n# Go: add go install tools to PATH\nexport PATH="$HOME/go/bin:$PATH"\n' \
        >> /etc/bash.bashrc; \
    fi

# ── GoReleaser ──────────────────────────────────────────────────────────────────
ARG INSTALL_GORELEASER=0
RUN if [ "$INSTALL_GORELEASER" = "1" ]; then \
      echo 'deb [trusted=yes] https://repo.goreleaser.com/apt/ /' \
        > /etc/apt/sources.list.d/goreleaser.list && \
      apt-get update && apt-get install -y --no-install-recommends goreleaser && \
      rm -rf /var/lib/apt/lists/*; \
    fi

# ── Cleanup: remove compile-time -dev packages ─────────────────────────────────
# Deferred from the pyenv layer so that rvm/Ruby and Rust (which need gcc/make)
# can build successfully. Keep runtime libs (libssl3, zlib1g, etc.).
RUN apt-get purge -y --auto-remove \
      build-essential libssl-dev zlib1g-dev libbz2-dev libreadline-dev \
      libsqlite3-dev libncursesw5-dev tk-dev libxml2-dev \
      libxmlsec1-dev libffi-dev liblzma-dev 2>/dev/null || true && \
    rm -rf /var/lib/apt/lists/*

# ── Agent shell utilities ───────────────────────────────────────────────────────
# What agent CLIs reach for when they shell out. Each one that is missing costs
# a failed turn, and the agent cannot install it: entrypoint.sh drops root
# before the agent shell exists, so nothing in the container can `apt-get`.
# rg, file, column and bc are here because each one failed with `command not
# found` in a real agent session: `file` under Claude Code, Copilot and Kiro
# alike. Codex prompts its model to prefer rg. Claude Code is the exception
# for rg only: its Bash tool wraps its own bundled ripgrep, so the missing
# binary never surfaced there.
#
# Unconditional, like the essentials layer, because these are not components:
# no `sandbox.conf` key, no allowlist fragment, and together roughly 20 MB on a
# multi-GB image. A separate layer AFTER the cleanup purge, not appended to the
# essentials list, so changing it rebuilds from here and does not recompile
# the pyenv layer's Python.
#
# `make` IS NOT REDUNDANT WITH build-essential. The pyenv layer installs it as
# a dependency of build-essential, and the cleanup purge above takes it away
# again with --auto-remove, so an image without ruby, db-clients or c-toolchain
# had no `make` at all and `make test` failed. Installed here, it is marked
# manual, so the later qmd-layer purge's --auto-remove does not reclaim it.
# That last point is reasoned, not observed: the `agents` integration variant
# does reach that purge (qmd=ON without KEEP_BUILD_TOOLCHAIN=1), but case 310,
# which checks `make`, runs on the default image.
#
# bsdextrautils is the package that ships `column` (and `hexdump`) on noble.
# Ubuntu names fd's binary `fdfind` to avoid a clash with an unrelated package,
# and that package is not installed, so `fd` is linked to it. Integration case
# 310 asserts every tool here is on PATH and runs.
RUN apt-get update && apt-get install -y --no-install-recommends \
      ripgrep fd-find tree file bsdextrautils bc make \
      sqlite3 zstd xxd less && \
    ln -s /usr/bin/fdfind /usr/local/bin/fd && \
    rm -rf /var/lib/apt/lists/*

# ── git's ownership check stays on for root ─────────────────────────────────────
# No safe.directory in the image's system config. git refuses a repository
# another user owns ("detected dubious ownership"), and on Colima a host bind's
# mount root shows as owned by root inside the container, so the sandbox user
# needs `*` (git 2.43 has no `/workspace/*` prefix form; measured, it still
# refuses). But root reads the system config too, and root's git would then run
# what an agent wrote into a repository's .git/config (core.fsmonitor, a hook)
# the first time a `docker exec` as root, docker's default here, ran git in it.
# v0.10.3 set it here and did exactly that. The user's own config carries it:
# entrypoint.sh: `trust_repositories_for_sandbox_user()`. Case 315 asserts both.

# ── Optional: kubectl ───────────────────────────────────────────────────────────
ARG INSTALL_KUBECTL=0
RUN if [ "$INSTALL_KUBECTL" = "1" ]; then \
      ARCH=$(uname -m | sed 's/x86_64/amd64/; s/aarch64/arm64/') && \
      KUBE_VERSION=$(curl -fsSL --retry 5 --retry-delay 2 --retry-all-errors https://dl.k8s.io/release/stable.txt) && \
      curl -fLO --retry 5 --retry-delay 2 --retry-all-errors "https://dl.k8s.io/release/${KUBE_VERSION}/bin/linux/${ARCH}/kubectl" && \
      install kubectl /usr/local/bin/kubectl && rm kubectl; \
    fi

# ── Optional: AWS CLI v2 ────────────────────────────────────────────────────────
ARG INSTALL_AWS_CLI=0
RUN if [ "$INSTALL_AWS_CLI" = "1" ]; then \
      ARCH=$(uname -m) && \
      curl -fsSL --retry 5 --retry-delay 2 --retry-all-errors "https://awscli.amazonaws.com/awscli-exe-linux-${ARCH}.zip" -o awscliv2.zip && \
      unzip awscliv2.zip && ./aws/install && rm -rf aws awscliv2.zip; \
    fi

# ── Optional: Azure CLI ─────────────────────────────────────────────────────────
ARG INSTALL_AZURE_CLI=0
RUN if [ "$INSTALL_AZURE_CLI" = "1" ]; then \
      curl -fsSL --retry 5 --retry-delay 2 --retry-all-errors -o /tmp/azcli.sh https://aka.ms/InstallAzureCLIDeb && \
      bash /tmp/azcli.sh && rm -f /tmp/azcli.sh; \
    fi

# ── Optional: GitHub CLI ────────────────────────────────────────────────────────
ARG INSTALL_GITHUB_CLI=0
RUN if [ "$INSTALL_GITHUB_CLI" = "1" ]; then \
      curl -fsSL --retry 5 --retry-delay 2 --retry-all-errors https://cli.github.com/packages/githubcli-archive-keyring.gpg | \
        dd of=/usr/share/keyrings/githubcli-archive-keyring.gpg && \
      chmod go+r /usr/share/keyrings/githubcli-archive-keyring.gpg && \
      echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/githubcli-archive-keyring.gpg] \
        https://cli.github.com/packages stable main" \
        > /etc/apt/sources.list.d/github-cli.list && \
      apt-get update && apt-get install -y --no-install-recommends gh && \
      rm -rf /var/lib/apt/lists/*; \
    fi

# ── DB client libraries + CLIs (general, reusable) ──────────────────────────────
# DB_CLIENTS: space-separated subset of {pg mysql mongo}. Installs CLIENT/dev
# libs and shells ONLY — never database servers. libpq/mysql are Ubuntu-main;
# mongosh comes from MongoDB's official apt repo. The mongo arm is one && list in
# a for/case followed by `rm …; fi`, so under -e a failure in it was ignored and
# the layer exited 0 without mongosh: it now fails the layer explicitly, loads
# the index fail-closed and checks the binary, as the mongo= server layer does
# (bugs review BLD-1; tests/test-dockerfile-layers.sh).
ARG DB_CLIENTS=""
RUN if [ -n "$DB_CLIENTS" ]; then \
      apt-get update; \
      for c in $DB_CLIENTS; do \
        case "$c" in \
          pg) \
            apt-get install -y --no-install-recommends libpq-dev postgresql-client ;; \
          mysql) \
            apt-get install -y --no-install-recommends default-libmysqlclient-dev default-mysql-client ;; \
          mongo) \
            { curl -fsSL --retry 5 --retry-delay 2 --retry-all-errors https://pgp.mongodb.com/server-8.0.asc \
                | gpg --dearmor -o /usr/share/keyrings/mongodb-server-8.0.gpg && \
              echo "deb [ signed-by=/usr/share/keyrings/mongodb-server-8.0.gpg ] https://repo.mongodb.org/apt/ubuntu noble/mongodb-org/8.0 multiverse" \
                > /etc/apt/sources.list.d/mongodb-org-8.0.list && \
              apt-get update --error-on=any && apt-get install -y --no-install-recommends mongodb-mongosh && \
              test -x /usr/bin/mongosh; } \
              || { echo "ERROR: db-clients=mongo: installing mongosh failed" >&2; exit 1; } ;; \
          *) echo "WARNING: unknown db-client '$c' — skipping" >&2 ;; \
        esac; \
      done; \
      rm -rf /var/lib/apt/lists/*; \
    fi

# ── Retain a runtime build toolchain (native extensions build at runtime) ───────
# The cleanup layer above purged build-essential. Ruby gems (pg, bcrypt, ...),
# DB driver gems, and Python source wheels compile at runtime, so put a minimal
# toolchain back when KEEP_BUILD_TOOLCHAIN=1 — set by build.sh for ruby, db-clients OR
# c-toolchain. This layer deliberately does not know WHICH: the arg is the whole
# interface, which is what lets `c-toolchain=ON` alone be sound without an image
# variant built to prove it (backlog F60).
ARG KEEP_BUILD_TOOLCHAIN=0
RUN if [ "$KEEP_BUILD_TOOLCHAIN" = "1" ]; then \
      apt-get update && apt-get install -y --no-install-recommends \
        build-essential libyaml-dev zlib1g-dev libssl-dev && \
      rm -rf /var/lib/apt/lists/*; \
    fi

# ── Optional: ImageMagick ───────────────────────────────────────────────────────
ARG INSTALL_IMAGEMAGICK=0
RUN if [ "$INSTALL_IMAGEMAGICK" = "1" ]; then \
      apt-get update && apt-get install -y --no-install-recommends imagemagick && \
      rm -rf /var/lib/apt/lists/*; \
    fi

# ── Optional: ffmpeg ────────────────────────────────────────────────────────────
# ffmpeg=ON: Ubuntu's ffmpeg and ffprobe, for code that converts audio or video
# (pydub, moviepy, fluent-ffmpeg). After the cleanup purge, like ImageMagick.
ARG INSTALL_FFMPEG=0
RUN if [ "$INSTALL_FFMPEG" = "1" ]; then \
      apt-get update && apt-get install -y --no-install-recommends ffmpeg && \
      rm -rf /var/lib/apt/lists/* && \
      ffmpeg -version >/dev/null && ffprobe -version >/dev/null; \
    fi

# ── Optional: tesseract OCR ─────────────────────────────────────────────────────
# tesseract=ON: Ubuntu's tesseract-ocr (English and orientation detection), plus
# a pack per tesseract-languages entry. A tesseract code's `_` is a `-` in the
# Debian package (no `_` in package names): chi_sim is tesseract-ocr-chi-sim.
# build.sh validates the codes; whether Ubuntu has a real package (not just a
# virtual name, which apt-cache show answers with nothing) is checked here, by
# name, before the install, so a wrong code fails saying which.
ARG INSTALL_TESSERACT=0
ARG TESSERACT_LANGUAGES=
RUN if [ "$INSTALL_TESSERACT" = "1" ]; then \
      apt-get update && \
      pkgs=(tesseract-ocr) && \
      for code in $TESSERACT_LANGUAGES; do \
        pkg="tesseract-ocr-${code//_/-}"; \
        if ! info="$(apt-cache show "$pkg" 2>/dev/null)" || [ -z "$info" ]; then \
          echo "ERROR: tesseract-languages=${code}: no ${pkg} package in Ubuntu's archive (sandbox.conf)." >&2; \
          exit 1; \
        fi; \
        pkgs+=("$pkg"); \
      done && \
      apt-get install -y --no-install-recommends "${pkgs[@]}" && \
      rm -rf /var/lib/apt/lists/* && \
      tesseract --list-langs >/dev/null; \
    fi

# ── Optional: poppler's PDF tools ───────────────────────────────────────────────
# poppler-utils=ON: Ubuntu's pdftotext, pdfinfo, pdftoppm and pdfimages.
# poppler-data by name: the library only recommends it, so --no-install-recommends
# leaves it out, and pdftotext then drops every line of Chinese, Japanese or
# Korean whose font the PDF does not embed, with exit 0 and a word on stderr only
# (seen with 24.02.0, 2026-12-28).
ARG INSTALL_POPPLER_UTILS=0
RUN if [ "$INSTALL_POPPLER_UTILS" = "1" ]; then \
      apt-get update && apt-get install -y --no-install-recommends poppler-utils poppler-data && \
      rm -rf /var/lib/apt/lists/* && \
      pdftotext -v 2>/dev/null && pdftoppm -v 2>/dev/null && test -d /usr/share/poppler/cMap; \
    fi

# ── Optional: Git LFS ───────────────────────────────────────────────────────────
# git-lfs=ON: Ubuntu's git-lfs, with its filter in /etc/gitconfig, so git in the
# container writes an LFS-tracked file on checkout, not its pointer, and stores a
# pointer on commit. A build-time layer because nothing in a running container
# is root. Ubuntu's package writes the filter itself; `git lfs install --system`
# keeps that true if it ever stops, and --skip-repo touches no repository.
# The limits: with git-lfs's own, a checkout needing an object from a server the
# firewall drops waited past 12 minutes before failing; each try dials about four
# times, so 10 s and 2 retries still took ~3 minutes. A connection whose address
# self-healing admits connects in ~2 s within one attempt, and stays admitted for
# the next dial, so a 5 s dial timeout loses it nothing (measured 2026-12-16).
# A repository's config, or ~/.gitconfig, overrides them.
ARG INSTALL_GIT_LFS=0
RUN if [ "$INSTALL_GIT_LFS" = "1" ]; then \
      apt-get update && apt-get install -y --no-install-recommends git-lfs && \
      rm -rf /var/lib/apt/lists/* && \
      git lfs install --system --skip-repo && \
      git config --system lfs.dialtimeout 5 && \
      git config --system lfs.transfer.maxretries 2 && \
      git lfs version >/dev/null && \
      git config --system --get filter.lfs.process >/dev/null; \
    fi

# ── Optional: wkhtmltopdf runtime libs + standalone binary ───────────────────────
# Installs the Qt/X11/font libraries the wkhtmltopdf binary links against (so a
# gem-vendored binary can run) AND the official standalone binary (so non-Ruby
# projects get a working wkhtmltopdf). No conflict: wicked_pdf points at its own
# gem binary; a system binary on PATH does not override it.
# The .deb comes from GitHub releases, and `--retry 5 --retry-delay 2` gave up in
# 10 s: a GitHub outage of a few minutes (504s) failed the nightly's native image
# on 2026-11-08. Without --retry-delay curl backs off 1 s, 2 s, 4 s ...: --retry 8
# keeps trying for 256 s (measured against a server answering 503).
ARG INSTALL_WKHTMLTOPDF=0
RUN if [ "$INSTALL_WKHTMLTOPDF" = "1" ]; then \
      apt-get update && apt-get install -y --no-install-recommends \
        libxrender1 libxext6 libx11-6 libfontconfig1 libjpeg-turbo8 \
        fontconfig xfonts-base xfonts-75dpi && \
      ARCH="$(dpkg --print-architecture)" && \
      curl -fsSL --retry 8 --retry-all-errors -o /tmp/wkhtmltox.deb \
        "https://github.com/wkhtmltopdf/packaging/releases/download/0.12.6.1-3/wkhtmltox_0.12.6.1-3.jammy_${ARCH}.deb" && \
      apt-get install -y --no-install-recommends /tmp/wkhtmltox.deb && \
      rm -f /tmp/wkhtmltox.deb && rm -rf /var/lib/apt/lists/*; \
    fi

# ── Optional: Playwright browser OS dependencies ────────────────────────────────
# Installs the shared libraries and fonts Playwright's browsers link against —
# NOT the browsers themselves, which are ~500 MB fetched at container run time
# into the group-mounted ~/.cache/ms-playwright.
#
# THIS LAYER IS THE ONLY PLACE THIS CAN HAPPEN. entrypoint.sh permanently drops
# root via `capsh --user=` before the agent shell exists, so no runtime reconcile
# — the pattern the agent-tier tools and rvm use — can apt-get anything.
#
# The package list is Playwright's, not ours: `install-deps` reads the version's
# own dependency table for the detected distro. Hardcoding it here would rot
# silently against both new Playwright releases and Ubuntu's package renames
# (the t64 transition moved most of this set).
#
# The arg is the WHOLE interface: this layer reads no other build arg, which is
# what lets integration case 770 prove `PLAYWRIGHT_VERSION=<v> -> working deps`
# once and have it hold for every value the key can take (the same composition
# argument test-db-clients.sh makes for KEEP_BUILD_TOOLCHAIN, backlog F60).
# EMPTY is the skip — build.sh normalises both OFF and an unset key to it.
#
# Placed after the cleanup purge above, alongside imagemagick/wkhtmltopdf. One
# purge runs LATER than this layer: the qmd layer's, gated on INSTALL_QMD=1 AND
# KEEP_BUILD_TOOLCHAIN!=1. `install-deps` installs these packages explicitly, so
# apt marks them manual and `--auto-remove` does not reclaim them.
#
# THAT ARGUMENT IS REASONED, NOT OBSERVED, and this comment previously claimed
# integration case 730 observed it. It does not: `native` sets
# KEEP_BUILD_TOOLCHAIN=1 (via ruby and db-clients) and leaves qmd=OFF, so its
# condition is false there, and the same was true of the wkhtmltopdf precedent
# cited as evidence. `agents` reaches the purge, but with playwright=OFF. The one
# configuration that exercises it is `playwright=ON qmd=ON` with no
# ruby/db-clients/c-toolchain, which nothing in the corpus builds.
#
# The RESOLVED version is recorded at /etc/ai-containers-playwright-version. `ON`
# means "latest at build time", so the image cannot otherwise say which
# dependency list it was built against — and integration case 770 needs exactly
# that: it asks Playwright which packages this version wants and checks the image
# has them. Asking `playwright@latest` at case-run time instead would compare the
# image against a list published after it was built, and fail for drift rather
# than for a defect. `awk 'NR==1{print $NF}'` rather than stripping a literal
# "Version " prefix, so a change to that prefix does not silently empty the file
# — and NR==1 because a bare `{print $NF}` prints the last field of EVERY line,
# so one stray npm notice on stdout would write a multi-line marker that `test
# -s` still accepts;
# the `test -s` then fails the BUILD if it somehow did, rather than shipping an
# image whose only evidence of this layer is an empty file.
ARG PLAYWRIGHT_VERSION=
RUN if [ -n "$PLAYWRIGHT_VERSION" ]; then \
      apt-get update && \
      npx --yes "playwright@${PLAYWRIGHT_VERSION}" install-deps && \
      npx --yes "playwright@${PLAYWRIGHT_VERSION}" --version \
        | awk 'NR==1{print $NF}' > /etc/ai-containers-playwright-version && \
      test -s /etc/ai-containers-playwright-version && \
      rm -rf /var/lib/apt/lists/* /root/.npm; \
    fi

# ── shellcheck ─────────────────────────────────────────────────────────────────
# From Ubuntu's own archive, deliberately, not a pinned upstream release: this
# base is ubuntu:24.04 and CI pins `runs-on: ubuntu-24.04`, so apt hands back the
# SAME shellcheck the lint gate runs. Matching the gate is worth more here than
# being current — a newer binary reports findings the gate does not, and time
# spent on those is time spent on a lint nobody is blocked by.
#
# After the cleanup purge above, alongside imagemagick/wkhtmltopdf/playwright.
# `apt-get install` marks it manual, so the later qmd-layer purge's --auto-remove
# does not reclaim it.
ARG INSTALL_SHELLCHECK=0
RUN if [ "$INSTALL_SHELLCHECK" = "1" ]; then \
      apt-get update && \
      apt-get install -y --no-install-recommends shellcheck && \
      rm -rf /var/lib/apt/lists/*; \
    fi

# ── Optional: PostgreSQL server (in-container, for tests) ──────────────────────
# POSTGRES_VERSION: empty = skip; `latest` (from postgres=ON) or a major (17).
# From PGDG (apt.postgresql.org), `main` component ONLY — PGDG publishes betas
# in per-major components (`19`, `20`), so main alone can never install one.
# `latest` resolves through PGDG's own `postgresql` metapackage: the definition
# of "current" is PGDG's, not this file's. A major PGDG does not carry fails the
# build with the majors it does.
#
# create_main_cluster = false: the Debian packaging would otherwise create a
# cluster at BUILD time, owned by the `postgres` user, which nothing uses —
# services.d/postgres.sh initdb's a fresh one as the sandbox user at every start.
# en_US.UTF-8 is generated because the base image ships only C/C.utf8, and the
# adapter creates the cluster with the official postgres image's default
# collation (see services.d/postgres.sh).
#
# The resolved major is recorded at /etc/ai-containers/postgres-major: it is how
# the adapter finds /usr/lib/postgresql/<major>/bin, and what the runner compares
# against a pinned postgres= to warn about a stale image.
#
# After the cleanup purge above, alongside playwright/shellcheck: apt marks these
# packages manual, so the later qmd-layer purge's --auto-remove leaves them.
ARG POSTGRES_VERSION=
RUN if [ -n "$POSTGRES_VERSION" ]; then \
      apt-get update && \
      apt-get install -y --no-install-recommends locales gnupg && \
      locale-gen en_US.UTF-8 && \
      codename="$(. /etc/os-release && printf '%s' "$VERSION_CODENAME")" && \
      curl -fsSL --retry 5 --retry-delay 2 --retry-all-errors https://www.postgresql.org/media/keys/ACCC4CF8.asc \
        | gpg --dearmor -o /usr/share/keyrings/postgresql-pgdg.gpg && \
      echo "deb [signed-by=/usr/share/keyrings/postgresql-pgdg.gpg] https://apt.postgresql.org/pub/repos/apt ${codename}-pgdg main" \
        > /etc/apt/sources.list.d/postgresql-pgdg.list && \
      mkdir -p /etc/postgresql-common && \
      echo 'create_main_cluster = false' > /etc/postgresql-common/createcluster.conf && \
      apt-get update --error-on=any && \
      pgdg="$(apt-cache policy postgresql)" && \
      if ! grep -q 'apt.postgresql.org' <<<"$pgdg"; then \
        echo "ERROR: postgres=${POSTGRES_VERSION/latest/ON} in sandbox.conf: PGDG's package index (apt.postgresql.org) did not load, so the build would fall back to Ubuntu's own PostgreSQL." >&2; \
        exit 1; \
      fi && \
      major="$POSTGRES_VERSION" && \
      if [ "$major" = "latest" ]; then \
        major="$(apt-cache depends postgresql | sed -n 's/^ *Depends: postgresql-\([0-9][0-9]*\)$/\1/p' | head -1)"; \
        if [ -z "$major" ]; then \
          echo "ERROR: postgres=ON in sandbox.conf: could not resolve the newest major from PGDG's postgresql package for ${codename}." >&2; \
          exit 1; \
        fi; \
      fi && \
      if ! apt-cache show "postgresql-$major" >/dev/null 2>&1; then \
        echo "ERROR: postgres=${POSTGRES_VERSION/latest/ON} in sandbox.conf: PGDG has no postgresql-${major} for ${codename}." >&2; \
        echo "       Majors it does carry: $(apt-cache search --names-only '^postgresql-[0-9]+$' | sed 's/^postgresql-\([0-9]*\) .*/\1/' | sort -n | tr '\n' ' ')" >&2; \
        exit 1; \
      fi && \
      apt-get install -y --no-install-recommends "postgresql-$major" && \
      test -x "/usr/lib/postgresql/$major/bin/postgres" && \
      mkdir -p /etc/ai-containers && printf '%s\n' "$major" > /etc/ai-containers/postgres-major && \
      rm -rf /var/lib/apt/lists/*; \
    fi

# ── Optional: Redis server (in-container, for tests) ───────────────────────────
# INSTALL_REDIS=1 from redis=ON. Ubuntu's own redis-server (7.0 on 24.04): the key
# takes no version because the archive carries one. Its packaging would start the
# service at install time; the base image's policy-rc.d refuses that. Nothing
# uses the package's /etc/redis/redis.conf, redis user or /var/lib/redis:
# services.d/redis.sh starts a server of its own as the sandbox user, every
# option on its command line. After the cleanup purge, like the postgres layer.
ARG INSTALL_REDIS=0
RUN if [ "$INSTALL_REDIS" = "1" ]; then \
      apt-get update && apt-get install -y --no-install-recommends redis-server && \
      test -x /usr/bin/redis-server && test -x /usr/bin/redis-cli && \
      rm -rf /var/lib/apt/lists/*; \
    fi

# ── Optional: MySQL server (in-container, for tests) ───────────────────────────
# INSTALL_MYSQL=1 from mysql=ON. Ubuntu's own mysql-server (8.0 on 24.04): the
# key takes no version because the archive carries one. tzdata is for the time
# zone tables below.
#
# The package initialises /var/lib/mysql at install (181 MB, measured), which
# nothing uses, so it is emptied. In its place a TEMPLATE data directory is
# initialised once, here, with the time zone tables loaded as the official mysql
# image loads them — so a container start copies ~90 MB (~50 ms, measured)
# instead of running `mysqld --initialize-insecure` (~5.6 s) every time.
# services.d/mysql.sh copies it as the sandbox user, so it is world-readable;
# root has no password in it, which is the point of a throwaway test server, and
# nothing listens until the adapter starts a copy on loopback. The bootstrap
# server that loads the zones listens on no port at all (--skip-networking), and
# the layer waits for it to EXIT, not merely to accept the shutdown: the layer
# snapshot must not catch InnoDB mid-flush.
ARG INSTALL_MYSQL=0
RUN if [ "$INSTALL_MYSQL" = "1" ]; then \
      apt-get update && apt-get install -y --no-install-recommends mysql-server tzdata && \
      rm -rf /var/lib/apt/lists/* /var/lib/mysql/* && \
      tpl=/usr/share/ai-containers/mysql-template && bs=/tmp/mysql-bootstrap && \
      mkdir -p /usr/share/ai-containers "$bs" && chown mysql "$bs" && \
      mysqld --no-defaults --initialize-insecure --user=mysql --datadir="$tpl" \
        --innodb-redo-log-capacity=8388608 --log-error="$bs/init.log" && \
      mysqld --no-defaults --user=mysql --datadir="$tpl" --skip-networking --mysqlx=OFF \
        --socket="$bs/sock" --pid-file="$bs/pid" --log-error="$bs/err.log" \
        --skip-log-bin --innodb-redo-log-capacity=8388608 --daemonize && \
      mysql_tzinfo_to_sql /usr/share/zoneinfo 2>/dev/null | mysql --no-defaults --socket="$bs/sock" -uroot mysql && \
      mysqladmin --no-defaults --socket="$bs/sock" -uroot shutdown && \
      for _ in $(seq 1 300); do [ -e "$bs/pid" ] || break; sleep 0.2; done && \
      [ ! -e "$bs/pid" ] && \
      chmod -R a+rX "$tpl" && rm -rf "$bs" && \
      test -x /usr/sbin/mysqld && test -x /usr/bin/mysql && test -f "$tpl/mysql.ibd"; \
    fi

# ── Optional: MariaDB server (in-container, for tests) ─────────────────────────
# MARIADB_SERIES: empty = skip; `ubuntu` (mariadb=ON) for Ubuntu's own
# mariadb-server (10.11 on 24.04), or a release series (11.4) from MariaDB's own
# repository, installed from THAT series only (mariadb-server=1:<series>.*). The
# repository for a series is checked for before apt sees it, so a series MariaDB
# does not publish for this release fails here, by name, not as an apt 404.
# With db-clients=mysql, apt replaces MySQL's client with MariaDB's;
# libmysqlclient-dev stays (measured). Ubuntu's client answers to `mysql` too;
# MariaDB's own packages need mariadb-client-compat for that, so a pinned series
# installs it — a script that runs `mysql` works either way.
#
# As for MySQL: the package's own /var/lib/mysql is emptied, and a TEMPLATE data
# directory is initialised here, root with no password, the time zone tables
# loaded, for the adapter to copy at start. Its redo log is 8 MB, not the 96 MB
# default, so the copy is small; the adapter starts the server with the same
# size. mariadbd has no --daemonize, so the bootstrap server is started in the
# background and waited for — by answer, then by exit — before the snapshot.
# The adapter reads the package's character set from /etc/mysql/my.cnf, so the
# build fails without it: a server started with none serves latin1 before 11.8.
ARG MARIADB_SERIES=
RUN if [ -n "$MARIADB_SERIES" ]; then \
      apt-get update && \
      pkgs=(mariadb-server) && \
      if [ "$MARIADB_SERIES" != ubuntu ]; then \
        codename="$(. /etc/os-release && printf '%s' "$VERSION_CODENAME")" && \
        repo="https://dlm.mariadb.com/repo/mariadb-server/${MARIADB_SERIES}/repo/ubuntu" && \
        if ! curl -fsSL --retry 5 --retry-delay 2 --retry-all-errors -o /dev/null "$repo/dists/${codename}/Release"; then \
          echo "ERROR: mariadb=${MARIADB_SERIES} in sandbox.conf: MariaDB publishes no ${MARIADB_SERIES} series for Ubuntu ${codename} ($repo)." >&2; \
          exit 1; \
        fi && \
        curl -fsSL --retry 5 --retry-delay 2 --retry-all-errors -o /usr/share/keyrings/mariadb-keyring-2019.gpg \
          https://supplychain.mariadb.com/mariadb-keyring-2019.gpg && \
        echo "deb [signed-by=/usr/share/keyrings/mariadb-keyring-2019.gpg] $repo ${codename} main" \
          > "/etc/apt/sources.list.d/mariadb-${MARIADB_SERIES}.list" && \
        apt-get update --error-on=any && \
        pkgs=("mariadb-server=1:${MARIADB_SERIES}.*" "mariadb-client-compat=1:${MARIADB_SERIES}.*"); \
      fi && \
      apt-get install -y --no-install-recommends "${pkgs[@]}" tzdata && \
      rm -rf /var/lib/apt/lists/* /var/lib/mysql/* && \
      tpl=/usr/share/ai-containers/mariadb-template && bs=/tmp/mariadb-bootstrap && \
      mkdir -p /usr/share/ai-containers "$bs" && chown mysql "$bs" && \
      mariadb-install-db --no-defaults --user=mysql --datadir="$tpl" --auth-root-authentication-method=normal \
        --skip-test-db --innodb-log-file-size=8388608 > "$bs/init.log" 2>&1 && \
      ( mariadbd --no-defaults --user=mysql --datadir="$tpl" --skip-networking --socket="$bs/sock" \
          --pid-file="$bs/pid" --log-error="$bs/err.log" --skip-log-bin --innodb-log-file-size=8388608 \
          </dev/null >/dev/null 2>&1 & ) && \
      for _ in $(seq 1 300); do mariadb-admin --no-defaults --socket="$bs/sock" -uroot ping >/dev/null 2>&1 && break; sleep 0.2; done && \
      mariadb-tzinfo-to-sql /usr/share/zoneinfo 2>/dev/null | mariadb --no-defaults --socket="$bs/sock" -uroot mysql && \
      mariadb-admin --no-defaults --socket="$bs/sock" -uroot shutdown && \
      for _ in $(seq 1 300); do [ -e "$bs/pid" ] || break; sleep 0.2; done && \
      [ ! -e "$bs/pid" ] && \
      chmod -R a+rX "$tpl" && rm -rf "$bs" && \
      test -x /usr/sbin/mariadbd && test -x /usr/bin/mariadb && test -e /usr/bin/mysql && \
      test -f /etc/mysql/my.cnf && test -f "$tpl/mysql/global_priv.frm"; \
    fi

# ── Optional: MongoDB server (in-container, for tests) ─────────────────────────
# MONGO_SERIES: empty = skip; a release series (8.0 from mongo=ON, or a pinned
# 8.2). From MongoDB's own repository, the one the db-clients=mongo layer uses.
# Every series of a major is signed with that major's key — 8.2 and 8.3 with
# server-8.0.asc; there is no server-8.2.asc (measured) — so the key is the
# major's. The repository for one series is checked for before apt sees it, so a
# series MongoDB does not publish for this release fails here, by name, not as an
# apt 404. The server is installed from THAT series, whatever other MongoDB lists
# the image holds (db-clients=mongo adds 8.0's): mongodb-org-server=<series>.*.
# mongosh comes with it, as psql and mysql come with theirs. After the cleanup
# purge, like the other server layers.
ARG MONGO_SERIES=
RUN if [ -n "$MONGO_SERIES" ]; then \
      apt-get update && apt-get install -y --no-install-recommends gnupg && \
      codename="$(. /etc/os-release && printf '%s' "$VERSION_CODENAME")" && \
      major="${MONGO_SERIES%%.*}" && \
      repo="https://repo.mongodb.org/apt/ubuntu/dists/${codename}/mongodb-org/${MONGO_SERIES}" && \
      if ! curl -fsS --retry 5 --retry-delay 2 --retry-all-errors -o /dev/null "$repo/Release"; then \
        echo "ERROR: mongo=${MONGO_SERIES} in sandbox.conf: MongoDB publishes no ${MONGO_SERIES} series for Ubuntu ${codename} ($repo)." >&2; \
        exit 1; \
      fi && \
      curl -fsSL --retry 5 --retry-delay 2 --retry-all-errors "https://pgp.mongodb.com/server-${major}.0.asc" \
        | gpg --batch --yes --dearmor -o "/usr/share/keyrings/mongodb-server-${major}.0.gpg" && \
      echo "deb [ signed-by=/usr/share/keyrings/mongodb-server-${major}.0.gpg ] https://repo.mongodb.org/apt/ubuntu ${codename}/mongodb-org/${MONGO_SERIES} multiverse" \
        > "/etc/apt/sources.list.d/mongodb-org-${MONGO_SERIES}.list" && \
      apt-get update --error-on=any && \
      apt-get install -y --no-install-recommends mongodb-org-server="${MONGO_SERIES}.*" mongodb-mongosh && \
      test -x /usr/bin/mongod && test -x /usr/bin/mongosh && \
      rm -rf /var/lib/apt/lists/*; \
    fi

# ── Optional: PHP and Composer ─────────────────────────────────────────────────
# PHP_SERIES: empty = skip; `ubuntu` (php=ON) for Ubuntu's own PHP (8.3 on
# 24.04, the series read from its php-cli metapackage), or a series (8.4) from
# packages.sury.org — Ondřej Surý's Ubuntu repository, not the Launchpad PPA,
# which was frozen as deprecated in 2026-11. For a pin the repository is checked
# for this Ubuntu (its Release file) before apt sees it, its key is checked
# against the pinned fingerprint before it becomes a keyring, and the series is
# checked for by name, so a mistake fails here, saying what, not as an apt 404.
# Surý is trusted for PHP only and only in this layer: its php* packages win
# (990, so php=8.3 is Surý's 8.3 and not Ubuntu's), and so does its libpcre2,
# the one library its PHP needs newer than Ubuntu's (since 2026-12-11, every
# series for 24.04 depends on libpcre2-8-0 >= 10.47; Ubuntu has 10.42). Its
# other packages lose to Ubuntu's (100), and its source and preferences are
# removed at the end, so no later apt layer draws from it.
# Installs php<ver>-cli (never the php<ver> metapackage, which pulls Apache)
# with the baseline extensions a Laravel app needs, plus PHP_EXTENSIONS (names
# only, checked by build.sh), each checked for before the install so a missing
# one is named. http brings raphf: Ubuntu 24.04's php8.3-http cannot load
# without it and does not depend on it (measured); the build fails, quoting PHP,
# if PHP does not start cleanly, so no such extension ships broken. opcache is
# core from 8.5 on, with no package. Xdebug, when asked
# for, is installed with xdebug.mode=off: in any mode it slows every PHP
# process, Composer's included; XDEBUG_MODE turns it on per command.
# Composer is the latest stable at build time, checked against the SHA-256
# getcomposer.org publishes for it (`./build.sh --no-cache` for a newer one).
# After the cleanup purge, like the server layers: nothing compiled, every
# extension a package.
ARG PHP_SERIES=
ARG PHP_EXTENSIONS=
ARG SURY_PHP_FINGERPRINT=15058500A0235D97F5D10063B188E2B695BD4743
RUN if [ -n "$PHP_SERIES" ]; then \
      if [ "$PHP_SERIES" = ubuntu ]; then asked=php=ON; else asked="php=${PHP_SERIES}"; fi && \
      apt-get update && \
      if [ "$PHP_SERIES" = ubuntu ]; then \
        src="Ubuntu's archive" && \
        ver="$(apt-cache depends php-cli | sed -n 's/^ *Depends: php\([0-9][0-9]*\.[0-9][0-9]*\)-cli$/\1/p' | head -1)" && \
        if [ -z "$ver" ]; then \
          echo "ERROR: php=ON in sandbox.conf: no php<series>-cli behind Ubuntu's php-cli." >&2; \
          exit 1; \
        fi; \
      else \
        ver="$PHP_SERIES" && \
        codename="$(. /etc/os-release && printf '%s' "$VERSION_CODENAME")" && \
        repo=https://packages.sury.org/php && src="$repo" && \
        if ! curl -fsSL --retry 5 --retry-delay 2 --retry-all-errors -o /dev/null "$repo/dists/${codename}/Release"; then \
          echo "ERROR: php=${PHP_SERIES} in sandbox.conf: packages.sury.org publishes nothing for Ubuntu ${codename} ($repo)." >&2; \
          exit 1; \
        fi && \
        { command -v gpg >/dev/null || apt-get install -y --no-install-recommends gpg; } && \
        GNUPGHOME="$(mktemp -d)" && export GNUPGHOME && \
        curl -fsSL --retry 5 --retry-delay 2 --retry-all-errors -o "$GNUPGHOME/apt.gpg" https://packages.sury.org/php/apt.gpg && \
        fprs="$( { gpg --batch --show-keys --with-colons "$GNUPGHOME/apt.gpg" || true; } | awk -F: '$1=="pub"{p=1;next} p&&$1=="fpr"{print $10;p=0}')" && \
        if [ "$fprs" != "$SURY_PHP_FINGERPRINT" ]; then \
          echo "ERROR: php=${PHP_SERIES} in sandbox.conf: https://packages.sury.org/php/apt.gpg is not the pinned key ${SURY_PHP_FINGERPRINT} (it holds: ${fprs:-no key}). If Surý has rotated it, update SURY_PHP_FINGERPRINT in the Dockerfile from deb.sury.org." >&2; \
          exit 1; \
        fi && \
        install -m 0644 "$GNUPGHOME/apt.gpg" /usr/share/keyrings/ai-containers-sury-php.gpg && \
        rm -rf "$GNUPGHOME" && unset GNUPGHOME && \
        printf 'Package: php* libpcre2-*\nPin: origin packages.sury.org\nPin-Priority: 990\n\nPackage: *\nPin: origin packages.sury.org\nPin-Priority: 100\n' \
          > /etc/apt/preferences.d/ai-containers-sury-php && \
        echo "deb [signed-by=/usr/share/keyrings/ai-containers-sury-php.gpg] $repo ${codename} main" \
          > /etc/apt/sources.list.d/ai-containers-sury-php.list && \
        apt-get update --error-on=any && \
        madison="$(apt-cache madison "php${PHP_SERIES}-cli")" && \
        if ! grep -qF packages.sury.org <<<"$madison"; then \
          echo "ERROR: php=${PHP_SERIES} in sandbox.conf: packages.sury.org publishes no PHP ${PHP_SERIES} for Ubuntu ${codename} ($repo)." >&2; \
          exit 1; \
        fi; \
      fi && \
      pkgs=("php${ver}-cli") && \
      for ext in mbstring xml curl zip intl bcmath gd mysql pgsql sqlite3 readline opcache redis pcov; do \
        if [ "$ext" = opcache ] && dpkg --compare-versions "$ver" ge 8.5; then continue; fi; \
        if ! apt-cache show "php${ver}-${ext}" >/dev/null 2>&1; then \
          echo "ERROR: ${asked} in sandbox.conf: no php${ver}-${ext} package in ${src}, and every image gets ${ext} (the baseline)." >&2; \
          exit 1; \
        fi; \
        pkgs+=("php${ver}-${ext}"); \
      done && \
      for ext in $PHP_EXTENSIONS; do \
        if ! apt-cache show "php${ver}-${ext}" >/dev/null 2>&1; then \
          echo "ERROR: php-extensions=${ext}: no php${ver}-${ext} package in ${src} (sandbox.conf). An extension built into PHP (openssl, json, pcre, session, zlib, …) needs no entry." >&2; \
          exit 1; \
        fi; \
        pkgs+=("php${ver}-${ext}"); \
        if [ "$ext" = http ]; then pkgs+=("php${ver}-raphf"); fi; \
      done && \
      if ! apt-get install -y --no-install-recommends "${pkgs[@]}"; then \
        if [ "$PHP_SERIES" != ubuntu ]; then \
          echo "ERROR: ${asked} in sandbox.conf: apt refused Surý's packages. If it says a dependency is not going to be installed, a Surý package needs a newer library than Ubuntu's, which this layer prefers (priority 100); see docs/components/php.md." >&2; \
        fi; \
        exit 1; \
      fi && \
      if [ "$PHP_SERIES" != ubuntu ]; then \
        installed="$(dpkg-query -W -f='${Version}' "php${ver}-cli")" && \
        madison="$(apt-cache madison "php${ver}-cli")" && \
        if ! grep -qF "| ${installed} | https://packages.sury.org/" <<<"$madison"; then \
          echo "ERROR: php=${PHP_SERIES} in sandbox.conf: php${ver}-cli ${installed} did not come from packages.sury.org." >&2; \
          exit 1; \
        fi; \
      fi && \
      case " $PHP_EXTENSIONS " in \
        *" xdebug "*) printf 'xdebug.mode=off\n' > "/etc/php/${ver}/cli/conf.d/99-ai-containers-xdebug.ini" ;; \
      esac && \
      cd /tmp && \
      curl -fsSL --retry 5 --retry-delay 2 --retry-all-errors -o composer.phar https://getcomposer.org/download/latest-stable/composer.phar && \
      curl -fsSL --retry 5 --retry-delay 2 --retry-all-errors -o composer.phar.sha256sum https://getcomposer.org/download/latest-stable/composer.phar.sha256sum && \
      printf '%s  composer.phar\n' "$(awk '{print $1; exit}' composer.phar.sha256sum)" | sha256sum -c - && \
      install -m 0755 composer.phar /usr/local/bin/composer && rm -f composer.phar composer.phar.sha256sum && \
      rm -f /etc/apt/sources.list.d/ai-containers-sury-php.list /etc/apt/preferences.d/ai-containers-sury-php \
        /usr/share/keyrings/ai-containers-sury-php.gpg && \
      rm -rf /var/lib/apt/lists/* && \
      if ! startup="$(php -r '' 2>&1)" || [ -n "$startup" ]; then \
        echo "ERROR: ${asked} php-extensions=${PHP_EXTENSIONS} in sandbox.conf: PHP does not start cleanly:" >&2; \
        printf '%s\n' "$startup" >&2; \
        exit 1; \
      fi && \
      got="$(php -r 'echo PHP_MAJOR_VERSION.".".PHP_MINOR_VERSION;')" && \
      if [ "$got" != "$ver" ]; then \
        echo "ERROR: ${asked} in sandbox.conf: the image's php is ${got}, not ${ver}." >&2; \
        exit 1; \
      fi && \
      COMPOSER_ALLOW_SUPERUSER=1 composer --version --no-interaction >/dev/null; \
    fi

# ── Ruby runtime prerequisites (rvm is a per-user install at ~/.rvm, done at
# container start; nothing Ruby is baked). Retain the FULL ruby-build dependency
# set so `rvm install` compiles Ruby at runtime, pre-seed rvm's GPG keys so the
# runtime installer needs no keyserver, and bake a $HOME-relative conditional
# rc-source line (no runtime /etc write needed).
ARG RUBY_RUNTIME=0
# build.sh always co-sets KEEP_BUILD_TOOLCHAIN=1 when RUBY_RUNTIME=1 (ruby implies both,
# build.sh: `has_versions ruby ||`), and that earlier layer already installs build-essential / libssl-dev /
# libyaml-dev / zlib1g-dev — so this layer installs only the ruby-build-specific extras.
RUN if [ "$RUBY_RUNTIME" = "1" ]; then \
      if [ "$KEEP_BUILD_TOOLCHAIN" != "1" ]; then echo "ERROR: RUBY_RUNTIME=1 requires KEEP_BUILD_TOOLCHAIN=1 (build.sh co-sets them; this layer relies on that layer's build-essential/libssl-dev/libyaml-dev/zlib1g-dev)" >&2; exit 1; fi; \
      apt-get update && apt-get install -y --no-install-recommends \
        gnupg2 ca-certificates procps \
        autoconf bison patch \
        libreadline-dev libncurses-dev libffi-dev libgdbm-dev \
        libsqlite3-dev sqlite3 libgmp-dev libtool && \
      rm -rf /var/lib/apt/lists/* && \
      # Pre-seed rvm signing keys into /etc/skel so every sandbox user inherits
      # them and the runtime `rvm` installer skips the keyserver fetch.
      install -d -m 700 /etc/skel/.gnupg && \
      GNUPGHOME=/etc/skel/.gnupg gpg2 --batch --keyserver hkps://keyserver.ubuntu.com \
        --recv-keys 409B6B1796C275462A1703113804BB82D39DC0E3 \
                    7D2BAF1CF37B13E2069D6956105BD0E739499BDB && \
      chmod -R go-rwx /etc/skel/.gnupg && \
      # Source a per-user rvm when present (login + interactive shells).
      # The rvm_stored_umask line is what rvm's own modern loader sets, and rvm
      # checks for it BY NAME: without it, every bootstrap prints "your RVM loading
      # script /etc/profile.d/rvm.sh is deprecated and causes you to have umask g+w
      # set in your shell". That warning is a false positive here — it is a pure
      # heuristic (grep for this variable) and never measures a umask. The `umask
      # g+w` it describes came from the old SYSTEM-WIDE multi-user rvm loader, which
      # made a shared /usr/local/rvm group-writable; this is a per-user install and
      # the line below sets no umask. Capturing the umask before sourcing is also
      # what rvm expects a loader to do (__rvm_call_with_restored_umask restores it),
      # so this is the correct loader, not just a way to silence the check.
      # Only under bash, as an `if`: /etc/profile reads this file in any POSIX
      # shell, dash has no `source` (`sh -l` said "source: not found" for a
      # user with ~/.rvm), and a trailing `[ -s … ] && …` made sourcing it
      # return 1 for one without (review of RT-12; tests/test-profile-scripts.sh).
      printf '%s\n%s\n' \
        '[ -n "${rvm_stored_umask:-}" ] || export rvm_stored_umask=$(umask)' \
        'if [ -n "${BASH_VERSION:-}" ] && [ -s "$HOME/.rvm/scripts/rvm" ]; then source "$HOME/.rvm/scripts/rvm"; fi' \
        > /etc/profile.d/rvm.sh && \
      printf '\n%s\n' 'if [ -s "$HOME/.rvm/scripts/rvm" ]; then source "$HOME/.rvm/scripts/rvm"; fi' \
        >> /etc/bash.bashrc; \
    fi

# Ship the runtime rvm reconcile script (invoked by entrypoint as the sandbox user).
COPY rvm-reconcile.sh /usr/local/bin/rvm-reconcile.sh
RUN chmod +x /usr/local/bin/rvm-reconcile.sh

# Ship the default-Ruby linker (invoked by entrypoint as root, after the reconcile,
# to expose ruby/gem/bundle on /usr/local/bin for non-interactive shells).
COPY link-default-ruby.sh /usr/local/bin/link-default-ruby.sh
RUN chmod +x /usr/local/bin/link-default-ruby.sh
# android-sdk=ON: run by the entrypoint as the sandbox user, into the group's
# Android SDK volume. Nothing of the SDK itself is in the image.
COPY android-sdk-reconcile.sh /usr/local/bin/android-sdk-reconcile.sh
RUN chmod +x /usr/local/bin/android-sdk-reconcile.sh

# ── Agent-tier tool home (runtime-installed into the group-mounted ~/.ai-tools) ──
# Bake only scaffolding: PATH + uv env for login/interactive shells, the ~/.local/bin
# dir Claude Code's native path uses, and a tiny `npm-agent-tools` wrapper function
# (below). No baked npm prefix/globalconfig here on purpose: a $HOME/.npmrc `prefix=`
# line makes nvm's `nvm_die_on_prefix` check fail `nvm use <version>` outright (not
# just print a warning), breaking the node= multi-version workflow sandbox.conf
# advertises. agent-tools-reconcile.sh instead passes `--prefix` per npm invocation,
# which nvm does not object to — it inspects .npmrc/$PREFIX/$NPM_CONFIG_PREFIX, never
# a command's own flags. `npm-agent-tools` is a shell function, not an exported env
# var, so it preserves the `npm update -g` self-update workflow (see AGENTS.md)
# without exporting NPM_CONFIG_PREFIX globally, which would trip that same nvm check.
# The seven tools (Claude Code, Codex, Gemini, Copilot, graphify, Vale, MkDocs) install at
# container start via agent-tools-reconcile.sh; nothing agent-tier is baked.
#
# THE TOOL HOME'S BIN DIRS ARE NOT ON PATH. ~/.ai-tools is shared by every project in
# the group, so its npm/uv/bin dirs hold whatever ANY of them enabled — putting a
# directory on PATH exposes all of it, and `copilot` ran in a project with copilot=OFF.
# link-agent-tools.sh links exactly this project's AI_RUNTIME_TOOLS into /usr/local/bin,
# which every shell already has, so that is the one route onto PATH.
#
# npm-agent-tools is defined through eval, and only under bash: /etc/profile
# sources this file in whatever shell reads it, dash parses a whole command
# before running any of it, and a hyphen in a function name is a syntax error
# to it, so `sh -l` stopped right here (bugs review RT-12); bash in posix mode
# refuses the name too. `if`, not `&&`, so sourcing the file under dash still
# returns 0. Case 310 runs both, and tests/test-profile-scripts.sh runs the
# lines below under dash, bash and posix-mode bash.
#
# The last line exports TMPDIR from AI_AGENT_TMPDIR, the per-container folder
# the start-up (entrypoint.sh: `setup_agent_tmp()`) made, as the agent, in the
# group's /var/tmp volume. It is here and nowhere else on purpose: /var/tmp is
# writable by the agent and outlives the container, so no root process may take
# a folder in it as its temp directory, and the launcher passes AI_AGENT_TMPDIR,
# never TMPDIR. Only a login or interactive shell of the agent reads this file:
# the capsh shell, `docker exec ... bash -l` and an interactive
# `docker exec -it ... bash` (through /etc/bash.bashrc), but not a
# non-interactive `docker exec ... bash -c`. The start-up steps run through
# runuser, and the database services, do not.
# Never for root, whose id is 0. A TMPDIR already set wins, because the
# project's container.env reaches the agent's shell before this file runs.
# Only for a folder the shell can write and enter, else the shell keeps the
# default /tmp rather than a TMPDIR every tool would fail in. With this
# launcher, which passes AI_AGENT_TMP_RUNNING too, the agent's own shell has
# AI_AGENT_TMPDIR only once the start-up made the folder as that user; under
# one that does not, the start-up leaves it as passed, and the -w/-x test
# alone decides. A `docker exec` session gets the container's configured
# environment, AI_AGENT_TMPDIR included even after a failed start-up unset it,
# and takes the folder if it exists and that session's user can write and
# enter it.
RUN install -d /etc/skel/.local/bin && \
    printf '%s\n' \
      'export UV_TOOL_DIR="$HOME/.ai-tools/uv"' \
      'export UV_TOOL_BIN_DIR="$HOME/.ai-tools/uv/bin"' \
      'export UV_PYTHON_INSTALL_DIR="$HOME/.ai-tools/uv/python"' \
      'export PATH="$HOME/.local/bin:$PATH"' \
      'if [ -n "${BASH_VERSION:-}" ] && ! shopt -oq posix; then eval '\''npm-agent-tools() { npm --prefix "$HOME/.ai-tools/npm" "$@"; }'\''; fi' \
      'if [ -z "${TMPDIR:-}" ] && [ -n "${AI_AGENT_TMPDIR:-}" ] && [ -d "$AI_AGENT_TMPDIR" ] && [ -w "$AI_AGENT_TMPDIR" ] && [ -x "$AI_AGENT_TMPDIR" ] && [ "$(id -u)" != 0 ]; then export TMPDIR="$AI_AGENT_TMPDIR"; fi' \
      | tee /etc/profile.d/ai-tools.sh >> /etc/bash.bashrc

# Ship the runtime agent-tool scripts (invoked by entrypoint: reconcile as the sandbox
# user, linker as root).
COPY agent-tools-reconcile.sh /usr/local/bin/agent-tools-reconcile.sh
COPY link-agent-tools.sh /usr/local/bin/link-agent-tools.sh
RUN chmod +x /usr/local/bin/agent-tools-reconcile.sh /usr/local/bin/link-agent-tools.sh

# ── Agent CLIs other than Kiro are NOT baked — they install at container start ──

ARG ANGULAR_CLI_VERSION=""
RUN if [ -n "$ANGULAR_CLI_VERSION" ] && [ "$ANGULAR_CLI_VERSION" != "OFF" ]; then \
      if [ "$ANGULAR_CLI_VERSION" = "latest" ]; then \
        npm install -g @angular/cli; \
      else \
        npm install -g "@angular/cli@${ANGULAR_CLI_VERSION}"; \
      fi; \
    fi

ARG INSTALL_YARN=0
RUN if [ "$INSTALL_YARN" = "1" ]; then npm install -g yarn; fi

# pnpm — installed globally as root at build time (mirrors yarn). Node 24 and
# earlier bundle corepack and Node 26 does not, and either way a non-root
# sandbox user can't `corepack enable` / `npm i -g` at runtime because the nvm
# Node dir is root-owned, so pnpm is baked in instead.
ARG INSTALL_PNPM=0
RUN if [ "$INSTALL_PNPM" = "1" ]; then npm install -g pnpm; fi

ARG INSTALL_QMD=0
# @tobilu/qmd pulls in tree-sitter, which compiles native addons via node-gyp.
# build-essential was purged in the cleanup layer above, so reinstall the toolchain
# just for this layer. Purge it again to keep the image lean — but ONLY when the
# runtime toolchain isn't needed: ruby, db-clients or c-toolchain set KEEP_BUILD_TOOLCHAIN=1 and rely
# on build-essential surviving for runtime native compilation, so keep it then.
RUN if [ "$INSTALL_QMD" = "1" ]; then \
      apt-get update && apt-get install -y --no-install-recommends build-essential && \
      npm install -g @tobilu/qmd && \
      if [ "$KEEP_BUILD_TOOLCHAIN" != "1" ]; then apt-get purge -y --auto-remove build-essential; fi && \
      rm -rf /var/lib/apt/lists/*; \
    fi

ARG INSTALL_BUN=0
RUN if [ "$INSTALL_BUN" = "1" ]; then npm install -g bun; fi

# heroku-cli= in sandbox.conf: Heroku's CLI, from npm rather than Heroku's own
# archive, which carries a second Node (470 MB unpacked, against 380) and, for a
# version, has a commit id in its address. Empty skips the layer.
# Git's credential helper for Heroku goes in /etc/gitconfig: the CLI writes it into
# ~/.gitconfig by itself, which is the host's and read-only in the container, and
# without it a HEROKU_API_KEY would do for every command but `git push`.
ARG HEROKU_CLI_VERSION=""
RUN if [ -n "$HEROKU_CLI_VERSION" ]; then \
      npm install -g "heroku@${HEROKU_CLI_VERSION}" && \
      git config --system credential.https://git.heroku.com.helper '!heroku git:credentials' && \
      { npm cache clean --force >/dev/null 2>&1 || true; }; \
    fi

# ── npm= in sandbox.conf: the default Node's npm ────────────────────────────────
# Nothing in the container can replace it later: the Node install is root's and
# the agent shell never is root. Only the default Node: a version from node= keeps
# the npm it ships with, which a newer npm may not support (npm 12 refuses Node
# 20). Empty skips the layer. A pinned x.y.z must be what npm then reports, or the
# build fails rather than ship another version under that name. The last
# `npm install -g` layer, so changing the key rebuilds only what follows; it stays
# before link-node-globals.sh like the rest, which links no command of npm's own.
ARG NPM_VERSION=""
RUN if [ -n "$NPM_VERSION" ]; then \
      npm install -g "npm@${NPM_VERSION}" && \
      got="$(npm --version)" && \
      echo "npm ${got} for the default Node (npm=${NPM_VERSION})" && \
      case "$NPM_VERSION" in \
        *[!0-9.]*) ;; \
        *.*.*) [ "$got" = "$NPM_VERSION" ] || { echo "ERROR: npm=${NPM_VERSION} installed npm ${got}" >&2; exit 1; } ;; \
      esac && \
      { npm cache clean --force >/dev/null 2>&1 || true; }; \
    fi

# ── The commands the npm-global layers above installed, on PATH for every shell ──
# They land in the default node's bin directory, which only nvm puts on PATH:
# not in a non-interactive `docker exec … bash -c`, and not after `nvm use` to
# another version. link-node-globals.sh links each onto /usr/local/bin, and runs
# qmd and heroku under the default node whatever nvm selects: qmd requires node 22
# or later, heroku 20, and a project's `nvm use` must not take them away. It must stay AFTER every
# `npm install -g` layer: tests/test-link-node-globals.sh checks the order.
COPY link-node-globals.sh /tmp/link-node-globals.sh
RUN bash /tmp/link-node-globals.sh --pin @tobilu/qmd --pin heroku && rm -f /tmp/link-node-globals.sh

# ── Optional: Kiro CLI ──────────────────────────────────────────────────────────
ARG INSTALL_KIRO=0
RUN if [ "$INSTALL_KIRO" = "1" ]; then \
      curl -fsSL --retry 5 --retry-delay 2 --retry-all-errors -o /tmp/kiro.sh https://cli.kiro.dev/install && \
      bash /tmp/kiro.sh && rm -f /tmp/kiro.sh && \
      # Copy installed binaries to PATH; find them dynamically in case the
      # installer changes its default location.
      install_dir=$(dirname "$(command -v kiro-cli 2>/dev/null || find /root -name kiro-cli -type f 2>/dev/null | head -1)") && \
      if [ -z "$install_dir" ] || [ "$install_dir" = "." ]; then \
        echo "ERROR: kiro-cli install location not found"; exit 1; \
      fi && \
      # kiro-cli-chat / kiro-cli-term are optional: Kiro 3.x standalone builds
      # ship kiro-cli alone, so a missing one must not fail the loop.
      for bin in kiro-cli kiro-cli-chat kiro-cli-term; do \
        if [ -f "$install_dir/$bin" ]; then cp "$install_dir/$bin" /usr/local/bin/; fi; \
      done && \
      # Verify the install succeeded
      command -v kiro-cli >/dev/null || { echo "ERROR: kiro-cli not found after install"; exit 1; }; \
    fi

# ── Optional external tools (dtctl / dtmgd / …) ─────────────────────────────────
# Driven by TOOL_VERSIONS ("name=version;…"), generated by build.sh from
# sandbox.conf + tools.d/. Public tools install unauthenticated; private tools
# (private=yes) require the github_token BuildKit secret. See tools.d/*.conf.
ARG TOOL_VERSIONS=""
COPY tools.d /etc/ai-containers/tools.d
COPY tools-lib.sh /etc/ai-containers/tools-lib.sh
COPY install-tools.sh /tmp/install-tools.sh
RUN --mount=type=secret,id=github_token \
    TOOL_VERSIONS="$TOOL_VERSIONS" \
    GITHUB_TOKEN="$(cat /run/secrets/github_token 2>/dev/null || true)" \
    bash /tmp/install-tools.sh
COPY install-agent-skills.sh /usr/local/bin/install-agent-skills.sh
COPY start-services.sh /usr/local/bin/start-services.sh
COPY agent-tmp.sh /usr/local/bin/agent-tmp.sh
COPY copies-refresh.sh /usr/local/bin/copies-refresh.sh
COPY services.d /etc/ai-containers/services.d
RUN chmod +x /usr/local/bin/install-agent-skills.sh /usr/local/bin/start-services.sh /usr/local/bin/agent-tmp.sh /usr/local/bin/copies-refresh.sh

COPY refresh-ipset-allowlist.sh /usr/local/bin/
COPY capture-agent-destinations.sh /usr/local/bin/
COPY capture-blocked-traffic.sh /usr/local/bin/
COPY allowlist-domains.txt /tmp/
COPY allowlist-cidrs.txt /tmp/
COPY allowlist-proxy-domains.txt /tmp/
COPY entrypoint.sh /entrypoint.sh
# This one looks where a container's own ~/.claude/sessions landed
# (entrypoint.sh: `verify_claude_sessions()`). sandbox.sh asks for this label, and mounts
# none into an image without it, so neither of the two may be here alone: where the
# entrypoint does not call the check, the build ends.
RUN grep -qx verify_claude_sessions /entrypoint.sh || { echo 'ERROR: /entrypoint.sh does not call verify_claude_sessions, which the label ai-containers.claude-sessions promises.' >&2; exit 1; }
LABEL ai-containers.claude-sessions=checked
RUN chmod +x /usr/local/bin/refresh-ipset-allowlist.sh \
  /usr/local/bin/capture-agent-destinations.sh \
  /usr/local/bin/capture-blocked-traffic.sh \
  /entrypoint.sh

# npm's "New major version of npm available! … To update run: npm install -g
# npm@…" asks for what nobody in the container can do: the image's Node, and the
# npm it ships, belong to root, and the agent shell never is root, so the command
# fails with EACCES. The notice is off for every Node version; a value in
# container.env wins. Last in the file, so changing it rebuilds no other layer.
ENV NPM_CONFIG_UPDATE_NOTIFIER=false

WORKDIR /workspace
ENTRYPOINT ["/entrypoint.sh"]
