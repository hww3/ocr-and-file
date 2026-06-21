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

  Stdio.Readline readline = Stdio.Readline();
// Set a prompt.
   readline->set_prompt("> ");

  string prompt = "";
  array prompts = ({});
  array replies = ({});
  while(prompt = readline->read()) {
    prompts += ({ prompt });
  werror("Sending turn...\n");
  mixed err = catch {
     OpenAI.ChatCompletion r1= ai->chat->complete()
      ->model(CHAT_MODEL)
      ->system("You are a helpful and loveable, if somewhat cheeky assistant.");
     foreach(prompts; int cnt; string prompt) {
        r1->user(prompt);
        if(sizeof(replies) > cnt) 
           r1->assistant(replies[cnt]);
     }
     OpenAI.ChatCompletion  response = r1->send();

werror("got reply: %O\n", r1);

    string reply = response->first_content();
    replies += ({ reply });
    werror("Assistant reply: %s\n", reply);
    };

  if (err) {
    werror("Error: %s\n", Error.mkerror(err)->message());
    return 1;
  }
  }
  return 0;
}
