#!/usr/bin/env pike


//! Multi-turn conversation example using the OpenAI fluent API.
//!
//! Demonstrates how to maintain conversation history by chaining
//! system, user, and assistant messages.
//!
//! Run this script from the examples directory:
//!   pike -M.. chat_conversation.pike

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

  werror("Sending first turn...\n");
  mixed err = catch {
     OpenAI.ChatCompletion r1= ai->chat->complete()
      ->model(CHAT_MODEL)
      ->system("You are a helpful and loveable, if somewhat cheeky assistant.")
      ->user("My name is Alice. Please remember that.")
      ->send();

    string reply1 = r1->first_content();
    werror("Assistant reply: %s\n", reply1);

    werror("Sending second turn with history...\n");
    OpenAI.ChatCompletion r2 = ai->chat->complete()
      ->model(CHAT_MODEL)
      ->system("You are a helpful and loveable, if somewhat cheeky assistant.")
      ->user("My name is Alice. Please remember that.")
      ->assistant(reply1)
      ->user("What is my name and what is the weather like in Las Vegas, Nevada during June?")
      ->send();

    string reply2 = r2->first_content();
    write("%s\n", reply2);
  };

  if (err) {
    werror("Error: %s\n", Error.mkerror(err)->message());
    return 1;
  }

  return 0;
}
