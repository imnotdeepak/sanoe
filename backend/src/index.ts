import { Hono } from "hono";

// P0.2 skeleton: liveness only. The v1 API in §13 is built in later phases.
const app = new Hono();

// Minimal liveness response with no infrastructure details (§13).
app.get("/health", (c) => {
  c.header("Cache-Control", "no-store");
  return c.json({ status: "ok" });
});

// Typed errors (§13) and no stack traces in responses.
app.notFound((c) => c.json({ error: { code: "not_found" } }, 404));
app.onError((_error, c) => c.json({ error: { code: "temporary_failure" } }, 500));

export default app;
