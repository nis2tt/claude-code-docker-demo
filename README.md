# Claude Code in Docker — a step-by-step guide for Docker beginners

This folder shows how to run **Claude Code** inside a Docker container on an
Ubuntu host by **bind-mounting the existing host installation** instead of
re-installing it inside the image. A tiny C++ project is included so Claude
Code has something real to read, build, and modify.

The guide is written for someone who has **never used Docker before**.
Every command and every flag is explained.

---

## 1. Docker concepts in 5 minutes

Read this once before running any commands — the rest of the guide will make
much more sense.

| Concept | What it is | Analogy |
|---|---|---|
| **Image** | A read-only template — bytes on disk produced by a build. | A class. |
| **Container** | A running (or stopped) instance of an image. | An object. |
| **Dockerfile** | A recipe for building an image, one instruction per line. | A build script. |
| **Layer** | Each Dockerfile instruction creates a cached filesystem layer. Re-running a build reuses unchanged layers. | Git commits. |
| **Bind mount** | A host folder made directly visible inside the container. Edits in either place are seen on the other instantly. | A symlink across the host/container boundary. |
| **Volume** | Docker-managed storage (not a host path). We do **not** use volumes here. | A managed disk. |

Lifecycle: `docker build` produces an **image**; `docker run` starts a
**container** from that image; `--rm` deletes the container when it exits.
The image stays around for the next `docker run`.

---

## 2. How the host's Claude Code install is reused

Your host's Claude Code install lives in two places:

```
~/.claude/                              # user data: settings, sessions, credentials, plugins
~/.local/share/claude/versions/X.Y.Z    # the actual native ELF binary
~/.local/bin/claude                     # symlink -> the version above
```

Because the binary is a **self-contained native ELF** (the native installer,
not the npm install), the container does **not** need Node.js or npm. It
just needs:

1. A glibc-compatible base image (Ubuntu 24.04 → Ubuntu 24.04 = fine).
2. Three bind mounts at runtime — one for user data, one for the binary
   tree (mounted at the **host** path so the absolute symlink resolves —
   see §7), and one for the `~/.local/bin` directory containing the symlink
   (the directory itself must exist because Claude Code checks for it at
   startup; the Dockerfile adds it to `$PATH`).

That's why this Dockerfile only installs the C++ toolchain and a non-root
user; the `claude` binary arrives at runtime via mounts.

---

## 3. Prerequisites on the host

```bash
docker --version                                  # must print a version
groups | grep -q docker && echo "docker group: OK" || \
  echo "Add yourself to the docker group, then log out/in"
ls ~/.claude/                                     # should show settings.json, sessions/, etc.
ls ~/.local/share/claude/versions/                # should list one or more versions
which claude                                      # should print ~/.local/bin/claude
```

If any of those fail, fix that first. If `docker --version` fails, follow
Docker's official Ubuntu install guide.

---

## 4. Project layout

```
claude-docker-demo/
├── README.md                 # This guide
├── Dockerfile                # The image recipe (no Claude install inside!)
├── .dockerignore             # Files NOT to send to Docker daemon as build context
└── cpp_project/
    ├── CMakeLists.txt        # Minimal CMake config (C++17, builds 'hello')
    └── main.cpp              # Hello World C++ program
```

---

## 5. Walking through the Dockerfile, line by line

Open `Dockerfile` alongside this section. Each block is annotated below.

### `FROM ubuntu:24.04`
Every image starts from a base image. `ubuntu:24.04` is `name:tag`. On the
first build Docker pulls it from Docker Hub; later builds reuse the local
copy. Ubuntu 24.04 is chosen because it has the same glibc as your host —
the host-built `claude` binary will run unmodified.

### `ARG USER_UID=1000` / `ARG USER_GID=1000` / `ARG USERNAME=dev`
**Build-time** variables (`ARG`) — they exist only while the image is being
built. They are filled in via `docker build --build-arg ...`. We use them so
the in-container user has the **same numeric UID/GID as your host user**.
That keeps file ownership correct on bind-mounted folders.

> `ARG` vs `ENV`: `ARG` is build-time-only; `ENV` is set inside the running
> container too. Use `ARG` for things you only need during `docker build`.

### `ENV DEBIAN_FRONTEND=noninteractive`
During `apt-get install`, packages like `tzdata` would otherwise prompt for
input — which would hang the build. This env var silences such prompts.

### The `apt-get` block
```dockerfile
RUN apt-get update && \
    apt-get install -y --no-install-recommends \
        build-essential cmake git curl ca-certificates sudo locales && \
    locale-gen en_US.UTF-8 && \
    rm -rf /var/lib/apt/lists/*
```
Two important details for newcomers:

1. **`update` and `install` are chained in one `RUN`.** If they were in
   separate `RUN` instructions, Docker would cache the `update` layer and a
   later `install` could fetch stale package indexes.
2. **`rm -rf /var/lib/apt/lists/*` happens in the same layer.** Removing it
   in a later `RUN` would not shrink the image — once a file is in a layer,
   it stays there. Cleaning in the same `RUN` keeps the image small.

`build-essential` brings `gcc`/`g++`/`make`. `cmake` builds the C++ project.
`sudo` lets the non-root user run privileged commands inside the container.
**Notably absent: `nodejs`, `npm`, and any Claude install step** — the
binary comes from the host at runtime.

### Create a non-root user matching the host
```dockerfile
RUN if ! getent group ${USER_GID} >/dev/null; then \
        groupadd --gid ${USER_GID} ${USERNAME}; \
    fi && \
    if ! id -u ${USER_UID} >/dev/null 2>&1; then \
        useradd --uid ${USER_UID} --gid ${USER_GID} \
                --create-home --shell /bin/bash ${USERNAME}; \
    fi && \
    RESOLVED_USER=$(getent passwd ${USER_UID} | cut -d: -f1) && \
    echo "${RESOLVED_USER} ALL=(ALL) NOPASSWD:ALL" \
        > /etc/sudoers.d/${RESOLVED_USER} && \
    chmod 0440 /etc/sudoers.d/${RESOLVED_USER}
```
The `if` guards exist because Ubuntu 24.04 already ships with a default
user called `ubuntu` at UID `1000`. If your host user is also UID `1000`,
we **reuse** that account rather than failing. The `RESOLVED_USER` step
looks up whatever username actually owns the UID and grants it passwordless
sudo.

Why a non-root user at all? Because we are going to bind-mount a host
folder into `/workspace`. Anything the container writes there ends up on
the host filesystem with the container user's UID. If that's root, you'll
get root-owned files on your host that you'll need `sudo` to delete.

### `USER ${USER_UID}:${USER_GID}` / `WORKDIR /workspace` / `CMD ["bash"]`
- `USER` switches the default identity for everything that follows
  (including `docker run`).
- `WORKDIR` sets the directory you land in. It's auto-created if missing.
- `CMD` is the default command run when the container starts. We use
  `bash` to drop into an interactive shell. (`CMD` can be overridden on the
  command line; `ENTRYPOINT` cannot — that's the difference.)

---

## 6. Build the image

From inside `claude-docker-demo/`:

```bash
docker build \
  --build-arg USER_UID=$(id -u) \
  --build-arg USER_GID=$(id -g) \
  -t claude-cpp-dev \
  .
```

Flag-by-flag:

| Piece | Meaning |
|---|---|
| `docker build` | Build an image from a Dockerfile. |
| `--build-arg USER_UID=$(id -u)` | Pass your host user's numeric ID into the `ARG USER_UID`. `$(id -u)` runs on the host and is substituted by your shell. |
| `--build-arg USER_GID=$(id -g)` | Same, for group ID. |
| `-t claude-cpp-dev` | Tag the resulting image with this name so you can refer to it later. |
| `.` | The **build context** — the directory Docker sends to the daemon. `.dockerignore` filters out anything you don't want sent. |

Confirm it built:

```bash
docker images | grep claude-cpp-dev
```

> First build pulls Ubuntu and installs the C++ toolchain — expect a minute
> or two. Re-builds reuse cached layers and finish in seconds unless you
> change a Dockerfile line near the top.

---

## 7. Run the container — mounting the host's Claude Code

This is the heart of the setup. **Three** Claude-related bind mounts plus
one for the C++ project:

```bash
docker run --rm -it \
  -v "$HOME/.claude:/home/dev/.claude" \
  -v "$HOME/.local/share/claude:$HOME/.local/share/claude:ro" \
  -v "$HOME/.local/bin:/home/dev/.local/bin:ro" \
  -v "$(pwd)/cpp_project:/workspace" \
  claude-cpp-dev
```

Flag-by-flag:

| Piece | Meaning |
|---|---|
| `docker run` | Start a new container from an image. |
| `--rm` | Auto-delete the container when it exits. The image stays. |
| `-it` | `-i` keeps stdin open; `-t` allocates a TTY. Together you get a real interactive terminal. |
| `-v "$HOME/.claude:/home/dev/.claude"` | **User data.** Credentials, settings, sessions, plugins. Read-write so new sessions persist back to the host. |
| `-v "$HOME/.local/share/claude:$HOME/.local/share/claude:ro"` | **The binary tree.** Contains `versions/X.Y.Z` (the actual ELF). Mounted at the **host's** path inside the container (note both sides use `$HOME`), because the `claude` symlink in `~/.local/bin` uses an absolute target like `/home/<your-host-user>/.local/share/claude/versions/X.Y.Z`. Symlinks are resolved by the kernel against the container's filesystem, so the same absolute path must exist there. Read-only so the container can't auto-update your host install. |
| `-v "$HOME/.local/bin:/home/dev/.local/bin:ro"` | **The bin directory containing `claude`.** We mount the whole directory (not just the symlink file) for two reasons: (1) Claude Code checks at startup that `~/.local/bin` exists and warns if not — mounting only the file leaves the parent directory missing inside the container. (2) The Dockerfile prepends `/home/dev/.local/bin` to `$PATH`, so the symlink is found automatically. |
| `-v "$(pwd)/cpp_project:/workspace"` | The C++ project at `/workspace` (matches our `WORKDIR`). Edits made inside the container appear on the host immediately. |
| `claude-cpp-dev` | The image to run. The default `CMD ["bash"]` drops you into a shell. |

> If your host user is **not** UID 1000, the in-container username may be
> something other than `dev` (e.g. `ubuntu`, reused at UID 1000). In that
> case adjust the `~/.claude` and `~/.local/share/claude` mount targets to
> match — for example `/home/ubuntu/.claude` and
> `/home/ubuntu/.local/share/claude`. Run `id` and `echo $HOME` inside the
> container to see which it is.

---

## 8. Inside the container — verify everything works

You should now be at a `$` prompt inside the container. Try:

```bash
whoami                       # your host username (or 'dev'/'ubuntu')
id                           # uid/gid match your host user
which claude                 # ~/.local/bin/claude (e.g. /home/dev/.local/bin/claude)
claude --version             # the same version as on the host
ls ~/.claude/                # your host's settings & credentials
ls ~/.local/share/claude/versions/   # the same versions dir as on the host
```

Build and run the C++ project:

```bash
cd /workspace
cmake -S . -B build
cmake --build build
./build/hello
```

You should see:

```
Hello from Claude Code in Docker!
```

Now launch Claude Code itself:

```bash
claude
```

It should drop straight into the REPL **without asking you to log in** —
because `~/.claude/` is mounted, your existing credentials are already
there. Exit with `/exit` or `Ctrl-C` twice.

---

## 9. Try a Claude Code prompt on the C++ project

Inside the container, in `/workspace`, run `claude` and try:

> *Read main.cpp and add a function that reverses a string, then call it
> from main and print the original and the reversed string.*

or

> *Build the project with CMake and run the binary.*

Exit the container, then on the host:

```bash
cat /home/nis2tt/claude-docker-demo/cpp_project/main.cpp
```

The change Claude Code made inside the container is visible on the host.
That's the bind mount at work.

---

## 10. Notes & gotchas

- **glibc & architecture must match.** The host binary is dynamically
  linked against glibc and built for x86-64. Ubuntu 24.04 → Ubuntu 24.04 is
  safe. **Do not use Alpine** — it uses musl libc and the binary will not
  run. **Do not use an arm64 base image** unless your host is also arm64.
- **Auto-updates.** Claude Code periodically downloads new versions into
  `~/.local/share/claude/versions/`. The container can't trigger that
  (we mounted read-only) but the host will keep updating normally and the
  container picks up new versions on next run. Don't run `claude update`
  inside the container — let the host handle it.
- **File ownership.** UID/GID must match the host or bind-mounted writes
  will be owned by the wrong user. That's why we used `--build-arg`.
- **`~/.claude` is mounted read-write,** so session history and usage stats
  written inside the container persist back to the host. To isolate, add
  `:ro` to that mount as well. Auth still works; new session data won't be
  saved.
- **SELinux hosts** (RHEL/Fedora) need `:Z` on volume flags
  (`-v src:dst:Z`). Not needed on Ubuntu, mentioned for portability.
- **API-key alternative.** If you'd rather not mount credentials, set
  `-e ANTHROPIC_API_KEY=sk-ant-...` instead of mounting `~/.claude`.
- **Rebuilding.** Edit the Dockerfile and re-run the same `docker build`
  command — Docker reuses cached layers above your change.
- **Cleanup.** `docker images`, `docker rmi claude-cpp-dev`, and
  `docker system prune` reclaim space.
