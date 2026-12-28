# Bazel and Aspect

**For agents running in harnesses that can run commands in a sandbox:** DO NOT
run the `bazel` or `aspect` CLI commands in a sandboxed environment because they
make network requests that are blocked by said sandbox. ALWAYS run them outside
the harness' sandbox.

# Manual gRPC Tool Targets

`//src/tools:stream_events_cc_grpc`, `//src/tools:stream-events-client`, and
`//src/tools:stream-events-server` are tagged `manual` so default wildcard
commands (`bazel build //...`, `bazel test //...`, `aspect lint`) do not pull
in gRPC's dependency graph.

If you make any changes to `stream-events-client` or `stream-events-server` and
need to run linting, builds, or tests, you MUST explicitly include them:

```bash
bazel build //src/tools:stream-events-client //src/tools:stream-events-server
aspect lint //src/tools:stream-events-client //src/tools:stream-events-server
```
