#!/usr/bin/env pike


//! Structured JSON output example using the OpenAI fluent API.
//!
//! Demonstrates how to request and parse a JSON object response.
//!
//! Run this script from the examples directory:
//!   pike -M.. chat_json.pike

// API configuration constants.
// Change API_KEY to your OpenAI key (e.g., "sk-...") to use the official service.
constant API_KEY = "";

// Default base URL points to a local server.
// For OpenAI, use "https://api.openai.com".
constant API_BASE_URL = "http://127.0.0.1:8000";

// Model to use for chat completions.
constant CHAT_MODEL = "gpt-4o";

int main() {
  werror("Initializing OpenAI client...\n");
  object ai = OpenAI.Client(API_KEY, API_BASE_URL);

  werror("Sending structured JSON request...\n");
  mixed err = catch {
    object r = ai->chat->complete()
      ->model(CHAT_MODEL)
      ->system("You are a helpful assistant that outputs JSON.")
      ->user("Return a JSON object describing the book 'The Hobbit' with fields: title, author, year, genre")
      ->response_format("json_object")
      ->send();

    string text = r->first_content();
    werror("Raw response: %s\n", text);

    mapping book = Standards.JSON.decode(text);
    write("Title:  %s\n", book->title || "N/A");
    write("Author: %s\n", book->author || "N/A");
    write("Year:   %s\n", (string)(book->year || "N/A"));
    write("Genre:  %s\n", book->genre || "N/A");
  };

  if (err) {
    werror("Error: %s\n", Error.mkerror(err)->message());
    return 1;
  }

  return 0;
}
