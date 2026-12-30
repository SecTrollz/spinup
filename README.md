# Spinup: Ephemeral Authorized Workload

A Linux-first launcher for starting a temporary, isolated container and allowing a single launcher instance to authorize commands sent to its workload. Each run gets a new cryptographic identity. The workload receives the public verification key; the launcher retains the private signing key.

> **Security boundary:** This design aims to restrict access by other ordinary processes. It does not protect against host root, a compromised kernel or container runtime, or malware running with the launcher’s host-user privileges. Do not treat the container as a security boundary against a hostile host.

## Goals

- Start one temporary workload in a rootless container.
- Give each run a fresh identity; credentials from one run must not authorize another.
- Expose no network listener.
- Accept workload commands only through a private Unix-domain socket and a verified, non-replayed authorization request.
- Keep the launcher’s private key out of the container, its environment, command-line arguments, mounts, and logs.
- Clean up only resources created by the current run, including after errors and termination signals.

## Non-goals

- Defending against a privileged host administrator, kernel compromise, or a compromised container runtime.
- Preventing a compromised launcher or workload from abusing its own permissions.
- Making arbitrary programs securely controllable without an IPC adapter. A workload must provide an adapter or compatible command interface.
- Claiming that a key stored in ordinary process memory is inaccessible to every other process under the same host account.

## Supported environment

The initial implementation targets Linux with:

- Rootless Podman.
- A RAM-backed temporary directory for per-run IPC and transient files, where available.
- A workload image identified by an immutable digest.
- A workload adapter that implements the authenticated request protocol below.

Other operating systems and container runtimes are out of scope until separately designed and tested.

## Repository layout

```text
.
├── README.md
├── go.mod
├── cmd/
│   └── eaw/
│       └── main.go             # CLI entry point
├── internal/
│   ├── auth/
│   │   ├── keys.go             # Per-run key generation and signing
│   │   ├── protocol.go         # Canonical request and response types
│   │   └── verify.go           # Signature, expiry, and replay checks
│   ├── container/
│   │   ├── podman.go           # Rootless Podman lifecycle
│   │   └── config.go           # Validated container settings
│   ├── ipc/
│   │   ├── client.go           # Launcher-side Unix socket client
│   │   └── socket.go           # Socket creation and permissions
│   ├── run/
│   │   ├── lifecycle.go        # Start, supervise, stop, cleanup
│   │   └── cleanup.go          # Idempotent run-scoped cleanup
│   └── config/
│       └── config.go           # CLI/config validation
├── adapter/
│   └── README.md               # Requirements for workload adapters
├── examples/
│   └── workload-config.yaml    # Example configuration; no secrets
└── tests/
    ├── integration/
    └── security/
```

## Run lifecycle

1. **Validate inputs.** Require an image digest, workload command, and explicit command allowlist. Reject unsafe or unsupported configuration.
2. **Create run state.** Generate a unique run ID and a private temporary directory. Set restrictive directory and socket permissions.
3. **Generate identity.** Create a fresh Ed25519 keypair for this run. Keep the private key in launcher memory for the run’s lifetime. Provide only the public key and run ID to the workload adapter.
4. **Start the container.** Launch rootless Podman with the restrictions in [Container policy](#container-policy). Record the exact container ID returned for this run.
5. **Wait for readiness.** Connect only to the run’s Unix socket. Apply a startup timeout; fail closed if the adapter does not become ready.
6. **Authorize requests.** Use the protocol below for every command. Do not expose an unauthenticated command path.
7. **Stop and clean up.** On completion, error, or handled termination, stop and remove only this run’s container and temporary directory. Cleanup must be safe to call more than once.

## Container policy

The launcher must apply these defaults unless a documented workload requirement justifies a narrower exception:

- Rootless container execution.
- No network namespace connectivity and no published host ports.
- Read-only container root filesystem.
- Non-root user inside the container.
- All Linux capabilities dropped.
- Privilege escalation disabled.
- Process, memory, and CPU limits set.
- Seccomp policy enabled.
- No host container-runtime socket mounted.
- No host home directory, credentials, or unrelated host paths mounted.
- Only the required IPC directory mounted, with the smallest necessary access.
- Image referenced by digest, not a mutable tag alone.

Configuration that weakens these defaults must be explicit and visible in the CLI output. The launcher must not silently enable networking, privileged mode, host PID namespace, or broad host mounts.

## Authentication protocol

The protocol is challenge-response: the adapter creates a fresh nonce, and the launcher signs a canonical request containing that nonce. The adapter verifies the signature using the run’s public key.

A request contains:

```text
protocol_version
run_id
nonce
issued_at
expires_at
command
arguments
```

Requirements:

- Use Ed25519 through a maintained cryptographic library; do not implement cryptographic primitives.
- Sign a single documented canonical encoding. Reject ambiguous encodings and unknown protocol versions.
- Generate a fresh unpredictable nonce for each challenge.
- Bind the signature to the run ID, nonce, time window, command, and arguments.
- Reject invalid signatures, mismatched run IDs, expired requests, previously accepted nonces, unknown commands, and malformed or oversized messages.
- Maintain replay state for the full lifetime of the run.
- Do not log private keys, signed request payloads, or sensitive command arguments.

The Unix socket is the only supported command channel. Socket permissions and kernel-reported peer credentials are additional access controls; they do not replace signature verification. The workload adapter must not accept commands through a separate unauthenticated socket, HTTP endpoint, or stdin path.

## CLI specification

Initial command shape:

```text
eaw run --image IMAGE@sha256:DIGEST -- COMMAND [ARG...]
```

Proposed options:

```text
--timeout DURATION       Startup and command timeout
--memory LIMIT           Container memory limit
--cpus NUMBER            Container CPU limit
--pids-limit NUMBER      Maximum process count
--workdir PATH           Container working directory
--allow-command NAME     Add a permitted workload command
--keep-on-failure        Preserve non-secret diagnostics only
--config PATH            Load validated non-secret configuration
```

The CLI must reject mutable image references unless an explicit development-only option is enabled. Secret material must never be accepted through CLI arguments or environment variables.

## Configuration

Configuration may define:

- Image digest.
- Workload command and arguments.
- Resource limits.
- Startup timeout.
- Working directory.
- Explicit command allowlist.

Configuration must not contain private keys or secret tokens. Validate paths, sizes, durations, command names, and limits before starting a container. Print the effective non-secret configuration before launch.

## Cleanup and failure handling

Cleanup must:

- Stop and remove only the container ID created for the current run.
- Remove only the private temporary directory created for the current run.
- Avoid wildcards and avoid deleting paths derived from workload-controlled input.
- Run after normal completion, startup failure, command failure, timeout, and handled termination signals.
- Be idempotent: repeated cleanup attempts must not affect unrelated containers or files.
- Report cleanup failures without falsely claiming that cleanup succeeded.

The launcher must fail closed if it cannot establish the private IPC directory, verify the container configuration, authenticate the adapter, or complete required cleanup.

## Logging

Log run ID, lifecycle events, container ID, timestamps, and non-sensitive error details. Redact key material and request contents. Logs must not claim that the host is protected from privileged users or that RAM-backed storage guarantees secret confidentiality.

## Testing requirements

### Unit tests

- Keypair creation and signature verification.
- Canonical request encoding.
- Rejection of invalid, expired, malformed, and wrong-run requests.
- Replay detection.
- Command allowlist enforcement.
- Cleanup idempotence and path validation.

### Integration tests

- Start and stop a rootless container using a pinned test image.
- Confirm readiness timeout and startup-failure cleanup.
- Confirm authorized requests succeed.
- Confirm a different key, old run ID, or repeated nonce is rejected.
- Confirm the workload has no network connectivity and cannot access the host runtime socket.
- Confirm the launcher removes only resources created for the test run.

### Security tests

- Verify secrets do not appear in process arguments, environment, container mounts, or logs.
- Verify the socket has restrictive permissions.
- Verify invalid configuration cannot enable privileged execution or broad host mounts.
- Verify forced termination does not cause broad or unsafe cleanup.

## Build and usage

The initial release should provide:

```text
eaw --version
eaw run --help
eaw run --image IMAGE@sha256:DIGEST -- COMMAND [ARG...]
```

Builds and tests should run without requiring a privileged container daemon. Integration tests may require rootless Podman and must clearly report when the environment cannot run them.

## Acceptance criteria

A release is ready when:

- A run gets a unique identity and a previous run’s credentials cannot authorize it.
- The private signing key is never passed to the container.
- All workload commands require valid, fresh authorization.
- No network listener or runtime socket is exposed to the workload.
- The default container policy is enforced and tested.
- Cleanup is run-scoped, idempotent, and tested for normal and failure paths.
- Documentation clearly states the host trust boundary and does not promise protection against host-level compromise.
