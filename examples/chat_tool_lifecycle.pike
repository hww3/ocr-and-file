#!/usr/bin/env pike


//! Lifecycle hooks example — demonstrates before_call, after_call, and on_error
//! hooks on both ToolRunner (global) and ToolDefinition (per-tool).
//!
//! This example shows:
//! - Global before_call on ToolRunner: logs every tool invocation
//! - Global after_call on ToolRunner: logs every result
//! - Per-tool before_call on ToolDefinition: veto for forbidden paths
//! - Per-tool on_error on ToolDefinition: friendly error fallback
//!
//! Run from the project root:
//!   pike -M. examples/chat_tool_lifecycle.pike

// API configuration constants.
constant API_KEY      = "";
constant API_BASE_URL = "http://127.0.0.1:8000";
constant CHAT_MODEL   = "gemma4";

int main() {
  werror("Initializing OpenAI client...\n");
  OpenAI.Client ai = OpenAI.Client(API_KEY, API_BASE_URL);

  // -------------------------------------------------------------------------
  // Tool 1: get_weather — normal tool, no per-tool hooks
  // -------------------------------------------------------------------------
  OpenAI.ToolDefinition weather = OpenAI.ToolDefinition("get_weather")
    ->description("Get the current weather for a location.")
    ->param("location", "string", "City name, e.g. New York", 1)
    ->on_call(lambda(mapping args) {
        string loc = args->location || "unknown";
        return sprintf("The weather in %s is 72°F and sunny.", loc);
      });

  // -------------------------------------------------------------------------
  // Tool 2: read_file — per-tool before_call veto for /etc/ paths
  // -------------------------------------------------------------------------
  OpenAI.ToolDefinition reader = OpenAI.ToolDefinition("read_file")
    ->description("Read the contents of a file and return them as text.")
    ->param("path", "string", "Absolute or relative path to the file", 1)
    ->before_call(lambda(string name, mapping args) {
        if (has_prefix(args->path || "", "/etc/")) {
          werror("  [veto] read_file blocked: /etc/ access denied\n");
          return "Error: access to /etc/ is denied.";
        }
        return 0;
      })
    ->on_call(lambda(mapping args) {
        string path = args->path || "";
        if (!file_stat(path))
          return sprintf("Error: file '%s' does not exist.", path);
        return Stdio.read_file(path);
      });

  // -------------------------------------------------------------------------
  // Tool 3: risky_operation — per-tool on_error provides friendly fallback
  // -------------------------------------------------------------------------
  OpenAI.ToolDefinition risky = OpenAI.ToolDefinition("risky_operation")
    ->description("An operation that may fail. Use it to test error handling.")
    ->param("input", "string", "Some input value", 1)
    ->on_call(lambda(mapping args) {
        error("Simulated failure in risky_operation!\n");
      })
    ->on_error(lambda(string name, mapping args, mixed err) {
        werror("  [on_error] %s failed — providing fallback\n", name);
        return "The operation could not be completed. Please try a different approach.";
      });

  // -------------------------------------------------------------------------
  // ToolRunner with global before_call and after_call hooks
  // -------------------------------------------------------------------------
  werror("Running lifecycle hook demo with model %s ...\n", CHAT_MODEL);

  mixed err = catch {
    OpenAI.ChatCompletion result = OpenAI.ToolRunner(ai)
      ->model(CHAT_MODEL)
      ->before_call(lambda(string name, mapping args) {
          werror("  [before] calling %s with %O\n", name, args);
          return 0;
        })
      ->after_call(lambda(string name, mapping args, string result) {
          werror("  [after] %s returned: %s\n", name, result);
          return 0;
        })
      ->add_tool(weather)
      ->add_tool(reader)
      ->add_tool(risky)
      ->system("You are a helpful assistant. Use the provided tools to answer questions. "
               "Try to use the risky_operation tool with input 'test' and also get the weather in Paris.")
      ->user("Please get the weather in Paris and also run the risky_operation with input 'test'.")
      ->run();

    write("%s\n", result->first_content());
  };

  if (err) {
    werror("Error: %s\n", Error.mkerror(err)->message());
    return 1;
  }

  return 0;
}
