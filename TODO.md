# Project TODOs

## Resilience / Failsafe module (future standalone project)

A general-purpose Pike resilience library, inspired by Java's Failsafe and
Resilience4j. Possible features:

- **Retry policy** — max attempts, backoff strategies (fixed, exponential,
  jitter), retryable exception predicates
- **Circuit breaker** — open/half-open/closed states, failure threshold,
  reset timeout
- **Timeout** — per-call deadline, integrates with Pike backend or threads
- **Fallback** — value or function to invoke when all else fails
- **Bulkhead** — concurrency limiter (max simultaneous calls)
- **Fluent configuration interface**, e.g.:
  ```pike
  object policy = Resilience.RetryPolicy()
    ->max_attempts(3)
    ->backoff(5, 30)   // initial seconds, max seconds
    ->on_retry(lambda(int attempt, mixed err) { ... });

  mixed result = policy->call(lambda() { return api->do_something(); });
  ```
- Could wrap the OpenAI.Client calls transparently

## OpenAI module

### Done
- Typed response objects (`ChatCompletion`, `ChatMessage`, `ChatChoice`, etc.)
- Fluent request builders (`ChatRequest`, `EmbedRequest`, `TranscribeRequest`, etc.)
- Tool/function calling support (`ToolCall`, `FunctionCall`, `ChatRequest.tools()`, `ToolRunner`)
- Working examples for chat, vision, audio, embeddings, images, tool calling

### Tool calling — next steps

- **`ToolDefinition` builder class** — fluent API for constructing tool definitions
  and their callbacks in one place, rather than maintaining parallel arrays:
  ```pike
  OpenAI.ToolDefinition("get_weather")
    ->description("Get current weather for a location")
    ->param("location", "string", "City name", 1)  // name, type, description, required
    ->callback(lambda(mapping args) { return "72°F, sunny"; })
  ```
  `ToolRunner` would accept an array of `ToolDefinition` objects directly.

- **Tool calling lifecycle hooks** — `before_call` / `after_call` / `on_error`
  callbacks on `ToolRunner` (or `ToolDefinition`) to support:
  - Authorization — veto a call based on name/arguments, substitute an error result
  - Logging/auditing — record every invocation, arguments, and result
  - Rate limiting — throttle expensive tools
  - Argument sanitization/validation — normalize args before the callback sees them
  - Result caching/memoization — short-circuit deterministic tools

- **Parallel tool execution** — when the model returns multiple tool calls in one
  response, execute them concurrently via `Thread.Farm` rather than sequentially;
  collect all results before sending them back to the model

### Client / transport

- **Async/non-blocking client variant** — current `Protocols.HTTP` calls block the
  Pike backend event loop; a non-blocking variant would let `filer.pike`-style
  daemons use the module without stalling other callbacks

- **Streaming completions** — receive and surface partial response tokens as they
  arrive (server-sent events / chunked transfer); important for long tool-calling
  chains and interactive UIs

- **Built-in retry/backoff** — wrap requests with configurable retry on transient
  errors (5xx, connection failures); delegate to the Resilience module above once
  that exists, or provide a lightweight built-in policy in the meantime

### Other endpoints & polish

- Additional endpoints: fine-tuning, batch, files, vector stores
- Public release + getting-started guide
