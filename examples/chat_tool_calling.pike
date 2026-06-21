#!/usr/bin/env pike


//! Tool-calling example using the OpenAI ToolRunner auto-dispatch loop.
//!
//! Demonstrates the full tool-calling flow: the model receives tool
//! definitions, calls them, receives results, and produces a final response.
//!
//! Run this script from the examples directory:
//!   pike -M.. chat_tool_calling.pike
//!
//! Or from the project root:
//!   pike -M. examples/chat_tool_calling.pike

// API configuration constants.
constant API_KEY      = "";
constant API_BASE_URL = "http://127.0.0.1:8000";
constant CHAT_MODEL   = "gemma4";

int main() {
  werror("Initializing OpenAI client...\n");
  OpenAI.Client ai = OpenAI.Client(API_KEY, API_BASE_URL);

  // -------------------------------------------------------------------------
  // Tool definitions (OpenAI JSON Schema format)
  // -------------------------------------------------------------------------

  array(mapping) tool_defs = ({
    ([ "type": "function",
       "function": ([
         "name":        "get_weather",
         "description": "Get the current weather for a location.",
         "parameters":  ([
           "type":       "object",
           "properties": ([
             "location": ([ "type":        "string",
                            "description": "City name, e.g. New York" ]),
           ]),
           "required": ({ "location" }),
         ]),
       ]),
    ]),
    ([ "type": "function",
       "function": ([
         "name":        "add_numbers",
         "description": "Add two integers and return the sum.",
         "parameters":  ([
           "type":       "object",
           "properties": ([
             "a": ([ "type": "integer", "description": "First number" ]),
             "b": ([ "type": "integer", "description": "Second number" ]),
           ]),
           "required": ({ "a", "b" }),
         ]),
       ]),
    ]),
  });

  // -------------------------------------------------------------------------
  // Tool callbacks (mock implementations)
  // -------------------------------------------------------------------------

  mapping(string:function) callbacks = ([
    "get_weather": lambda(mapping args) {
      string loc = args->location || "unknown";
      werror("  [tool] get_weather(%O) called\n", loc);
      return sprintf("The weather in %s is 72°F and sunny.", loc);
    },
    "add_numbers": lambda(mapping args) {
      int a = (int)(args->a || 0);
      int b = (int)(args->b || 0);
      werror("  [tool] add_numbers(%d, %d) called\n", a, b);
      return sprintf("%d", a + b);
    },
  ]);

  // -------------------------------------------------------------------------
  // Run the tool-calling loop
  // -------------------------------------------------------------------------

  werror("Running tool-calling loop with model %s ...\n", CHAT_MODEL);

  mixed err = catch {
    OpenAI.ChatCompletion result = OpenAI.ToolRunner(ai)
      ->model(CHAT_MODEL)
      ->tools(tool_defs)
      ->callbacks(callbacks)
      ->system("You are a helpful assistant. Use the provided tools to answer questions.")
      ->user("What's the weather in New York? Also, what is 42 + 17?")
      ->run();

    write("%s\n", result->first_content());
  };

  if (err) {
    werror("Error: %s\n", Error.mkerror(err)->message());
    return 1;
  }

  return 0;
}
