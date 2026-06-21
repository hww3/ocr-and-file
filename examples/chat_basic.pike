#!/usr/bin/env pike


//! Basic chat completion example using the OpenAI fluent API.
//!
//! Run this script from the examples directory:
//!   pike -M.. chat_basic.pike

// API configuration constants.
// Change API_KEY to your OpenAI key (e.g., "sk-...") to use the official service.
constant API_KEY = "";

// Default base URL points to a local server.
// For OpenAI, use "https://api.openai.com".
constant API_BASE_URL = "http://127.0.0.1:8000";

// Model to use for chat completions.
constant CHAT_MODEL = "gemma4";

int main() {
  werror("Initializing OpenAI client...\n");
  OpenAI.Client ai = OpenAI.Client(API_KEY, API_BASE_URL);

  werror("Sending chat completion request...\n");
  mixed err = catch {
    OpenAI.ChatCompletion r = ai->chat->complete()
      ->model(CHAT_MODEL)
      ->user("What is the capital of France?")
      ->send();

    string text = r->first_content();
    write("%s\n", text);
  };

  if (err) {
    werror("Error: %s\n", Error.mkerror(err)->message());
    return 1;
  }

  return 0;
}
