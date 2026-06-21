#!/usr/bin/env pike


//! Moderation example using the OpenAI fluent API.
//!
//! Run this script from the examples directory:
//!   pike -M.. moderations.pike "Some text to evaluate"

constant API_KEY = "";
constant API_BASE_URL = "http://127.0.0.1:8000";

int main(int argc, array(string) argv) {
  if (argc < 2) {
    werror("Usage: pike -M.. moderations.pike <text>\n");
    return 1;
  }

  string text = argv[1];
  OpenAI.Client ai = OpenAI.Client(API_KEY, API_BASE_URL);

  mixed err = catch {
    OpenAI.ModerationResponse r = ai->moderations->moderate()
      ->input(text)
      ->send();

    write("Flagged: %s\n", r->is_flagged() ? "yes" : "no");

    if (!sizeof(r->results))
      return 0;

    array(string) names = indices(r->results[0]->categories->scores);
    sort(names);

    foreach (names, string name) {
      float score = r->results[0]->categories->scores[name];
      if (score > 0.1) {
        int flagged = r->results[0]->categories->flags[name];
        write("%s: %.3f (%s)\n", name, score, flagged ? "flagged" : "not flagged");
      }
    }
  };

  if (err) {
    werror("Error: %s\n", Error.mkerror(err)->message());
    return 1;
  }

  return 0;
}
