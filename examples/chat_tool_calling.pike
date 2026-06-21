#!/usr/bin/env pike


//! Tool-calling example using ToolDefinition and the ToolRunner auto-dispatch loop.
//!
//! Demonstrates the fluent ToolDefinition API: each tool's JSON Schema and
//! callback are defined together in one object, then registered with add_tool().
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
  // Tool definitions — schema and callback together in one object
  // -------------------------------------------------------------------------

  OpenAI.ToolDefinition weather = OpenAI.ToolDefinition("get_weather")
    ->description("Get the current weather for a location.")
    ->param("location", "string", "City name, e.g. New York", 1)
    ->on_call(lambda(mapping args) {
        string loc = args->location || "unknown";
        werror("  [tool] get_weather(%O) called\n", loc);
        return sprintf("The weather in %s is 72°F and sunny.", loc);
      });

	  OpenAI.ToolDefinition read_file = OpenAI.ToolDefinition("read_file")
	    ->description("Read the contents of a file.")
	    ->param("path", "string", "Path to the file", 1)
	    ->on_call(lambda(mapping args) {
	        string loc = args->path || "";
	        werror("  [tool] read_file(%O) called\n", loc);
			if(!loc || loc == "") return 0;
	        return Stdio.read_file(loc);
	      });


  OpenAI.ToolDefinition math = OpenAI.ToolDefinition("add_numbers")
    ->description("Add two integers and return the sum.")
    ->param("a", "integer", "First number", 1)
    ->param("b", "integer", "Second number", 1)
    ->on_call(lambda(mapping args) {
        int a = (int)(args->a || 0);
        int b = (int)(args->b || 0);
        werror("  [tool] add_numbers(%d, %d) called\n", a, b);
        return sprintf("%d", a + b);
      });

  // -------------------------------------------------------------------------
  // Run the tool-calling loop
  // -------------------------------------------------------------------------

  werror("Running tool-calling loop with model %s ...\n", CHAT_MODEL);

  mixed err = catch {
    OpenAI.ChatCompletion result = OpenAI.ToolRunner(ai)
      ->model(CHAT_MODEL)
      ->add_tool(weather)
      ->add_tool(math)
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
